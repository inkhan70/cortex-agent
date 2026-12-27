#!/usr/bin/env python3
"""Cortex local memory API.

A thin, standard-library-only HTTP wrapper around minimemory's FederatedBrain.
It adds no intelligence of its own: routing, retrieval and storage all come
from minimemory, and final natural-language answers are ALWAYS produced by the
Cortex LLM, never by this service.

Endpoints (JSON in, JSON out):
    GET  /health           -> service + minimemory health
    POST /memory/recall    -> route + retrieve evidence for a query
    POST /memory/search    -> search one domain (or routed domains)
    POST /memory/remember  -> explicit remember / learn (content or Q&A)
    POST /memory/bundle    -> route + retrieve + frame compact memory context

Run:
    python server.py --root ~/minimemory_data --port 8765
"""

from __future__ import annotations

import argparse
import json
import re
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any, Dict, List, Optional

try:
    from minimemory import FederatedBrain, __version__ as MINIMEMORY_VERSION
except ImportError:  # pragma: no cover - surfaced as an HTTP 500 at runtime
    FederatedBrain = None  # type: ignore[assignment]
    MINIMEMORY_VERSION = "unavailable"

# ---------------------------------------------------------------------------
# Limits: memory lookups are advisory context, never a hard dependency, so
# every request is bounded and fast.
# ---------------------------------------------------------------------------
MAX_QUERY_CHARS = 4_000
MAX_CONTENT_CHARS = 8_000
MAX_TOP_K = 12
MAX_DOMAINS = 3
MAX_EVIDENCE_PER_DOMAIN = 4
DEFAULT_TOP_K = 8
DEFAULT_MAX_CONTEXT_CHARS = 4_000


def _clamp(value: Any, lo: int, hi: int, default: int) -> int:
    try:
        n = int(value)
    except (TypeError, ValueError):
        return default
    return max(lo, min(hi, n))


class MemoryApi:
    """Thread-safe facade over one FederatedBrain instance."""

    def __init__(self, root: str) -> None:
        if FederatedBrain is None:
            raise RuntimeError(
                "minimemory is not installed. Run: pip install --no-build-isolation ."
            )
        self.root = root
        self.brain = FederatedBrain(root)
        from minimemory.profile import ProfileStore
        self.profile = ProfileStore(root)
        # minimemory's SQLite stores are internally locked (check_same_thread
        # = False + per-store RLock); this outer lock additionally serialises
        # multi-store operations such as route()/retrieve() for consistency.
        self.lock = threading.RLock()

    # -- helpers ----------------------------------------------------------

    def _route_for_remember(self, content: str) -> str:
        """Pick the single best-fitting domain for an explicit remember."""
        try:
            ranked = self.brain.route(content, max_domains=1)
            if ranked and ranked[0].get("score", 0.0) > 0:
                return str(ranked[0]["domain"])
        except Exception:
            pass
        return "memory"

    # -- endpoint bodies ----------------------------------------------------

    def health(self) -> Dict[str, Any]:
        with self.lock:
            checks = self.brain.health()
        domains = {
            name: store.get("count", 0)
            for name, store in checks.get("domains", {}).items()
        }
        return {
            "status": "SUCCESS",
            "service": "cortex-memory-api",
            "minimemory_version": MINIMEMORY_VERSION,
            "ok": bool(checks.get("ok", False)),
            "root": str(self.root),
            "domains": domains,
        }

    def recall(self, body: Dict[str, Any]) -> Dict[str, Any]:
        query = str(body.get("query", "")).strip()[:MAX_QUERY_CHARS]
        if not query:
            return {"status": "ERROR", "error": "query must be a non-empty string"}
        top_k = _clamp(body.get("top_k"), 1, MAX_TOP_K, DEFAULT_TOP_K)
        max_domains = _clamp(body.get("max_domains"), 1, MAX_DOMAINS, MAX_DOMAINS)
        with self.lock:
            bundle = self.brain.retrieve(query, max_domains=max_domains, top_k=top_k)
        return {"status": "SUCCESS" if bundle["results"] else "EMPTY_MEMORY",
                "query": query, "domains": bundle["domains"],
                "results": bundle["results"], "by_domain": bundle["by_domain"]}

    def search(self, body: Dict[str, Any]) -> Dict[str, Any]:
        query = str(body.get("query", "")).strip()[:MAX_QUERY_CHARS]
        if not query:
            return {"status": "ERROR", "error": "query must be a non-empty string"}
        top_k = _clamp(body.get("top_k"), 1, MAX_TOP_K, DEFAULT_TOP_K)
        domain = body.get("domain")
        if domain and str(domain) not in self.brain.stores:
            # A search must never create a new database.
            return {"status": "ERROR", "error": "unknown domain"}
        with self.lock:
            if domain:
                results = self.brain.retrieve(
                    query, domains=[str(domain)], top_k=top_k
                )["results"]
            else:
                results = self.brain.retrieve(query, top_k=top_k)["results"]
        return {"status": "SUCCESS" if results else "EMPTY_MEMORY",
                "query": query, "results": results}

    def remember(self, body: Dict[str, Any]) -> Dict[str, Any]:
        question = str(body.get("question", "")).strip()
        answer = str(body.get("answer", "")).strip()
        content = str(body.get("content", "")).strip()
        domain = str(body.get("domain", "")).strip() or None
        memory_type = str(body.get("memory_type", "")).strip() or None
        source = str(body.get("source", "")).strip() or None
        confidence = body.get("confidence")
        importance = body.get("importance")
        metadata = body.get("metadata") if isinstance(body.get("metadata"), dict) else None

        if question and answer:
            with self.lock:
                target = domain or "qna"
                memory_id = self.brain.remember_qna(
                    question[:MAX_QUERY_CHARS],
                    answer[:MAX_CONTENT_CHARS],
                    domain=target,
                    source=source or "user",
                    confidence=float(confidence) if isinstance(confidence, (int, float)) else None,
                    metadata=metadata,
                )
                return {"status": "REMEMBERED", "id": memory_id, "domain": target, "kind": "qna"}

        if not content:
            return {"status": "ERROR",
                    "error": "provide 'content' or a 'question'+'answer' pair"}

        content = content[:MAX_CONTENT_CHARS]
        with self.lock:
            target = domain or self._route_for_remember(content)
            memory_id = self.brain.remember(
                content,
                domain=target,
                memory_type=memory_type or "semantic",
                source=source or "user",
                confidence=float(confidence) if isinstance(confidence, (int, float)) else None,
                importance=float(importance) if isinstance(importance, (int, float)) else 0.5,
                metadata=metadata,
            )
        return {"status": "REMEMBERED", "id": memory_id, "domain": target, "kind": "memory"}

    def bundle(self, body: Dict[str, Any]) -> Dict[str, Any]:
        """Route, retrieve and frame a compact memory context for the LLM.

        The framer only groups retrieved evidence under domain headings. It
        never generates new prose and never invents facts: similarity is
        evidence, not truth.
        """
        query = str(body.get("query", "")).strip()[:MAX_QUERY_CHARS]
        if not query:
            return {"status": "ERROR", "error": "query must be a non-empty string"}
        top_k = _clamp(body.get("top_k"), 1, MAX_TOP_K, DEFAULT_TOP_K)
        max_domains = _clamp(body.get("max_domains"), 1, MAX_DOMAINS, MAX_DOMAINS)
        max_context = _clamp(
            body.get("max_context_chars"), 500, 20_000, DEFAULT_MAX_CONTEXT_CHARS
        )

        with self.lock:
            routed = self.brain.route(query, max_domains=max_domains)
            bundle = self.brain.retrieve(
                query,
                domains=[r["domain"] for r in routed],
                top_k=max(top_k, MAX_EVIDENCE_PER_DOMAIN * max_domains),
            )

        results: List[Dict[str, Any]] = bundle["results"]
        if not results:
            return {"status": "EMPTY_MEMORY", "query": query, "domains": [],
                    "memory_context": "", "evidence_count": 0}

        # Deduplicate: content-hash first, then per-domain caps. Evidence is
        # already sorted best-first by minimemory.
        seen: set[str] = set()
        per_domain: Dict[str, List[Dict[str, Any]]] = {}
        for item in results:
            key = re.sub(r"\s+", " ", item.get("content", "")).strip().casefold()
            if key in seen:
                continue
            seen.add(key)
            domain = str(item.get("domain", "memory"))
            bucket = per_domain.setdefault(domain, [])
            if len(bucket) < MAX_EVIDENCE_PER_DOMAIN:
                bucket.append(item)

        blocks: List[str] = []
        total = 0
        for domain in bundle["domains"]:
            items = per_domain.get(domain, [])
            if not items:
                continue
            lines = [f"[{domain.upper()}]"]
            for item in items:
                snippet = " ".join(str(item.get("content", "")).split())
                provenance = (
                    f"(source={item.get('source', '?')}, "
                    f"confidence={item.get('confidence', '?')})"
                )
                entry = f"- {snippet} {provenance}"
                remaining = max_context - total
                if remaining <= len(lines[0]) + 10:
                    break
                if len(entry) > remaining - 1:
                    entry = entry[: max(0, remaining - 4)] + "..."
                lines.append(entry)
                total += len(entry) + 1
            if len(lines) > 1:
                blocks.append("\n".join(lines))

        memory_context = "\n\n".join(blocks)
        if len(memory_context) > max_context:
            memory_context = memory_context[: max_context - 3].rstrip() + "..."
        return {"status": "SUCCESS" if memory_context else "EMPTY_MEMORY",
                "query": query, "domains": bundle["domains"],
                "memory_context": memory_context,
                "evidence_count": sum(len(v) for v in per_domain.values())}


def make_handler(api: MemoryApi) -> type:
    class Handler(BaseHTTPRequestHandler):
        server_version = "CortexMemoryAPI/1.0"

        def _send(self, code: int, payload: Dict[str, Any]) -> None:
            raw = json.dumps(payload).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)

        def _local_request(self) -> bool:
            """Refuse web pages reaching the loopback service.

            Browsers send ``Origin`` on cross-site requests, and a DNS
            rebinding attack arrives with a foreign ``Host`` name.
            """
            if self.headers.get("Origin"):
                return False
            if self.server.server_address[0] not in ("127.0.0.1", "::1"):
                return True  # the operator passed --allow-remote
            host = (self.headers.get("Host") or "").rsplit(":", 1)[0]
            return host in ("127.0.0.1", "localhost", "[::1]")

        def _read_json(self) -> Dict[str, Any]:
            try:
                length = int(self.headers.get("Content-Length", "0") or 0)
            except ValueError:
                return {}
            if length <= 0 or length > 1_000_000:
                return {}
            raw = self.rfile.read(length)
            try:
                data = json.loads(raw.decode("utf-8"))
            except (ValueError, UnicodeDecodeError):
                return {}
            return data if isinstance(data, dict) else {}

        def log_message(self, fmt: str, *args: Any) -> None:  # quiet by default
            pass

        def do_GET(self) -> None:  # noqa: N802
            path = self.path.split("?", 1)[0]
            if not self._local_request():
                self._send(403, {"status": "ERROR", "error": "forbidden"})
            elif path == "/profile":
                self._send(200, api.profile.export())
            elif path == "/health":
                self._send(200, api.health())
            else:
                self._send(404, {"status": "ERROR", "error": f"unknown path {path}"})

        def do_POST(self) -> None:  # noqa: N802
            path = self.path.split("?", 1)[0]
            routes = {
                "/memory/recall": api.recall,
                "/memory/search": api.search,
                "/memory/remember": api.remember,
                "/memory/bundle": api.bundle,
                "/profile/tracking": lambda b: api.profile.set_tracking(b.get("enabled")),
                "/profile/observe": lambda b: {"recorded": api.profile.observe(b.get("text", ""), b.get("offline") is True)},
                "/profile/clear": lambda b: api.profile.clear(),
                "/profile/delete": lambda b: api.profile.delete(),
            }
            handler = routes.get(path)
            if handler is None:
                self._send(404, {"status": "ERROR", "error": f"unknown path {path}"})
                return
            content_type = self.headers.get("Content-Type", "")
            if not self._local_request() or not content_type.lower().startswith("application/json"):
                self._send(403, {"status": "ERROR", "error": "forbidden"})
                return
            body = self._read_json()
            try:
                payload = handler(body)
            except ValueError as exc:
                payload = {"status": "ERROR", "error": str(exc)}
            except Exception as exc:  # keep the server alive on any bug
                payload = {"status": "ERROR", "error": f"internal error: {exc}"}
            code = 400 if payload.get("status") == "ERROR" else 200
            self._send(code, payload)

    return Handler


def main() -> None:
    parser = argparse.ArgumentParser(description="Cortex local memory API")
    parser.add_argument("--root", default="~/minimemory_data",
                        help="directory holding the memory SQLite databases")
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, default=8765)
    parser.add_argument("--allow-remote", action="store_true",
                        help="permit a non-loopback --host (there is no authentication)")
    args = parser.parse_args()
    if args.host not in ("127.0.0.1", "localhost", "::1") and not args.allow_remote:
        parser.error("refusing to expose the memory API without --allow-remote")

    root = str(Path(args.root).expanduser())
    api = MemoryApi(root)
    server = ThreadingHTTPServer((args.host, args.port), make_handler(api))
    print(f"cortex-memory-api on http://{args.host}:{args.port} (root={root}, "
          f"minimemory={MINIMEMORY_VERSION})")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        api.brain.close()
        server.server_close()


if __name__ == "__main__":
    main()
