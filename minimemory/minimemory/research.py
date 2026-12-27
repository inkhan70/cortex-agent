"""Opt-in web research for MiniMemory.

Search results and fetched pages are untrusted reference material. This module
never executes downloaded content or treats it as an instruction.
"""
from __future__ import annotations

import json
import os
import re
import socket
import urllib.parse
import urllib.request
from dataclasses import asdict, dataclass
from html import unescape
from typing import List, Optional


@dataclass
class ResearchResult:
    title: str
    url: str
    snippet: str = ""
    source: str = "unknown"
    published: Optional[str] = None
    content: str = ""


def _public_http_url(url: str) -> str:
    parsed = urllib.parse.urlparse(url)
    if parsed.scheme not in ("http", "https") or not parsed.hostname:
        raise ValueError("Only public HTTP(S) URLs are allowed")
    host = parsed.hostname.lower()
    if host in {"localhost", "localhost.localdomain"} or host.endswith(".local"):
        raise ValueError("Local network addresses are not allowed")
    try:
        addresses = socket.getaddrinfo(host, parsed.port or (443 if parsed.scheme == "https" else 80))
        for item in addresses:
            ip = item[4][0].split("%", 1)[0]
            # Reject private, loopback, link-local, multicast and reserved ranges.
            import ipaddress
            addr = ipaddress.ip_address(ip)
            if not addr.is_global:
                raise ValueError("Local or non-public network addresses are not allowed")
    except socket.gaierror as exc:
        raise ValueError("Could not resolve research URL") from exc
    return url


def _request_json(url: str, timeout: int = 12) -> dict:
    req = urllib.request.Request(url, headers={"User-Agent": "MiniMemoryResearch/0.10 (+https://example.invalid)"})
    with urllib.request.urlopen(req, timeout=timeout) as response:
        if response.status != 200:
            raise RuntimeError("Search provider returned HTTP %s" % response.status)
        raw = response.read(2_000_000)
    return json.loads(raw.decode("utf-8", "replace"))


class _SafeRedirectHandler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        _public_http_url(newurl)
        return super().redirect_request(req, fp, code, msg, headers, newurl)


class WebResearch:
    """Search Google (existing legacy CSE credentials) and DuckDuckGo (DDGS extra)."""

    def search(self, query: str, provider: str = "auto", limit: int = 8) -> List[ResearchResult]:
        query = query.strip()
        if not query:
            raise ValueError("Research query cannot be empty")
        if len(query) > 500:
            raise ValueError("Research query is too long (maximum 500 characters)")
        limit = max(1, min(int(limit), 20))
        providers = [provider] if provider != "auto" else ["duckduckgo", "google"]
        errors = []
        for name in providers:
            try:
                if name in ("ddg", "duckduckgo"):
                    return self._duckduckgo(query, limit)
                if name == "google":
                    return self._google(query, limit)
                raise ValueError("Provider must be auto, duckduckgo, or google")
            except (ImportError, RuntimeError, ValueError, OSError) as exc:
                errors.append("%s: %s" % (name, exc))
        raise RuntimeError("No search provider succeeded. " + " | ".join(errors))

    @staticmethod
    def _duckduckgo(query: str, limit: int) -> List[ResearchResult]:
        try:
            from ddgs import DDGS
        except ImportError as exc:
            raise ImportError("Install the optional search extra: pip install '.[research]'") from exc
        rows = DDGS().text(query, max_results=limit, backend="duckduckgo")
        results = []
        for row in rows:
            url = row.get("href") or row.get("url") or ""
            if not url:
                continue
            results.append(ResearchResult(
                title=str(row.get("title", "Untitled"))[:300],
                url=url,
                snippet=str(row.get("body", row.get("snippet", "")))[:1200],
                source="duckduckgo",
            ))
        return results

    @staticmethod
    def _google(query: str, limit: int) -> List[ResearchResult]:
        key = os.getenv("GOOGLE_CSE_API_KEY")
        cx = os.getenv("GOOGLE_CSE_ID")
        if not key or not cx:
            raise RuntimeError("Google CSE requires GOOGLE_CSE_API_KEY and GOOGLE_CSE_ID; availability is limited for new customers")
        params = urllib.parse.urlencode({"key": key, "cx": cx, "q": query, "num": min(limit, 10)})
        data = _request_json("https://www.googleapis.com/customsearch/v1?" + params)
        return [ResearchResult(
            title=str(row.get("title", "Untitled"))[:300],
            url=str(row.get("link", "")),
            snippet=str(row.get("snippet", ""))[:1200],
            source="google-cse",
        ) for row in data.get("items", []) if row.get("link")]

    @staticmethod
    def fetch(url: str, max_chars: int = 12000) -> str:
        url = _public_http_url(url)
        req = urllib.request.Request(url, headers={"User-Agent": "MiniMemoryResearch/0.10", "Accept": "text/html,text/plain"})
        opener = urllib.request.build_opener(_SafeRedirectHandler())
        with opener.open(req, timeout=15) as response:
            content_type = response.headers.get("Content-Type", "")
            if not ("text/html" in content_type or "text/plain" in content_type or not content_type):
                raise ValueError("Only HTML and plain-text pages can be read")
            raw = response.read(1_500_000)
        text = raw.decode("utf-8", "replace")
        text = re.sub(r"(?is)<(script|style|noscript|svg)\b.*?</\1>", " ", text)
        text = re.sub(r"(?s)<[^>]+>", " ", text)
        text = unescape(text)
        return re.sub(r"\s+", " ", text).strip()[:max(500, min(max_chars, 30000))]

    def research(self, query: str, provider: str = "auto", limit: int = 8, fetch_pages: bool = False) -> List[ResearchResult]:
        results = self.search(query, provider, limit)
        if fetch_pages:
            for item in results:
                try:
                    item.content = self.fetch(item.url)
                except (OSError, ValueError, RuntimeError) as exc:
                    item.content = "[Page fetch skipped: %s]" % exc
        return results


def results_as_dict(results: List[ResearchResult]) -> list:
    return [asdict(item) for item in results]
