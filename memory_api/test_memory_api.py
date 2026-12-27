"""End-to-end tests for the Cortex local memory API (server.py).

Starts the real HTTP server against a real FederatedBrain in a temp
directory, then exercises routing, retrieval, framing and the explicit
remember pathway over the wire.
"""

import json
import shutil
import sys
import tempfile
import threading
import urllib.error
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import pytest  # noqa: E402

from memory_api.server import MemoryApi, make_handler  # noqa: E402
from http.server import ThreadingHTTPServer  # noqa: E402


@pytest.fixture()
def api_root(tmp_path):
    return tmp_path / "memdata"


@pytest.fixture()
def server_url(api_root):
    server = ThreadingHTTPServer(("127.0.0.1", 0), make_handler(MemoryApi(str(api_root))))
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    yield f"http://127.0.0.1:{server.server_address[1]}"
    server.shutdown()
    server.server_close()


def _call(base, method, path, body=None):
    url = f"{base}{path}"
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method,
                                 headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=10) as resp:
            return resp.status, json.loads(resp.read().decode())
    except urllib.error.HTTPError as exc:
        return exc.code, json.loads(exc.read().decode())


def _seed(base):
    facts = [
        ({"content": "Photosynthesis converts light energy into chemical energy in plants.",
          "domain": "science", "source": "book", "confidence": 0.95}),
        ({"content": "Forests are ecosystems containing trees, plants, birds and other organisms.",
          "domain": "nature", "source": "book", "confidence": 0.94}),
        ({"content": "Deforestation releases stored carbon and contributes to global warming and climate change.",
          "domain": "environment", "source": "report", "confidence": 0.9}),
        ({"content": "Trees absorb carbon dioxide and produce oxygen.",
          "domain": "nature", "source": "book", "confidence": 0.93}),
    ]
    for body in facts:
        code, payload = _call(base, "POST", "/memory/remember", body)
        assert code == 200 and payload["status"] == "REMEMBERED"


def test_health(server_url, api_root):
    code, payload = _call(server_url, "GET", "/health")
    assert code == 200
    assert payload["ok"] is True
    assert payload["service"] == "cortex-memory-api"
    assert "science" in payload["domains"]


def test_remember_and_recall_roundtrip(server_url):
    _seed(server_url)
    code, payload = _call(server_url, "POST", "/memory/recall",
                          {"query": "How do plants use sunlight in forests?"})
    assert code == 200 and payload["status"] == "SUCCESS"
    domains = set(payload["domains"])
    assert {"nature", "science"}.issubset(domains)
    contents = " ".join(r["content"] for r in payload["results"])
    assert "Photosynthesis" in contents or "photosynthesis" in contents.lower()
    assert "Forest" in contents or "forest" in contents.lower()


def test_bundle_frames_multiple_domains(server_url):
    _seed(server_url)
    code, payload = _call(server_url, "POST", "/memory/bundle",
                          {"query": "How do forests affect climate?"})
    assert code == 200 and payload["status"] == "SUCCESS"
    ctx = payload["memory_context"]
    assert "[NATURE]" in ctx
    assert "[ENVIRONMENT]" in ctx or "[SCIENCE]" in ctx
    assert "How do forests affect climate?" not in ctx  # query never embedded in context
    assert "(source=" in ctx  # provenance retained


def test_unrelated_query_is_empty(server_url):
    _seed(server_url)
    code, payload = _call(server_url, "POST", "/memory/bundle",
                          {"query": "What is the capital of Japan?"})
    assert code == 200
    assert payload["status"] == "EMPTY_MEMORY"
    assert payload["memory_context"] == ""


def test_empty_database_returns_empty_memory(server_url):
    code, payload = _call(server_url, "POST", "/memory/recall",
                          {"query": "anything at all"})
    assert code == 200
    assert payload["status"] == "EMPTY_MEMORY"
    assert payload["results"] == []


def test_search_single_domain(server_url):
    _seed(server_url)
    code, payload = _call(server_url, "POST", "/memory/search",
                          {"query": "trees oxygen", "domain": "nature"})
    assert code == 200 and payload["status"] == "SUCCESS"
    assert all(r["domain"] == "nature" for r in payload["results"])
    assert payload["results"], "expected at least one nature result"


def test_remember_qna_pair(server_url):
    code, payload = _call(server_url, "POST", "/memory/remember",
                          {"question": "What is SQLite?",
                           "answer": "An embedded SQL database stored in one file.",
                           "source": "book"})
    assert code == 200 and payload["status"] == "REMEMBERED"
    assert payload["kind"] == "qna" and payload["domain"] == "qna"


def test_malformed_and_invalid_requests(server_url):
    # missing query
    code, payload = _call(server_url, "POST", "/memory/recall", {"query": ""})
    assert code == 400 and payload["status"] == "ERROR"
    # remember without content
    code, payload = _call(server_url, "POST", "/memory/remember", {})
    assert code == 400 and payload["status"] == "ERROR"
    # unknown path
    code, payload = _call(server_url, "POST", "/memory/nope", {})
    assert code == 404
    code, payload = _call(server_url, "GET", "/nope")
    assert code == 404


def test_bundle_respects_context_limit(server_url):
    # Tiny limits are clamped to the documented 500-char minimum.
    code, payload = _call(server_url, "POST", "/memory/bundle",
                          {"query": "How do forests affect climate?",
                           "max_context_chars": 10})
    assert code == 200
    assert len(payload["memory_context"]) <= 500

    # A long fact gets truncated (with an ellipsis) inside the limit.
    long_fact = ("Deforestation and afforestation policies " + "detail " * 200).strip()
    _call(server_url, "POST", "/memory/remember",
          {"content": long_fact, "domain": "environment", "source": "report"})
    code, payload = _call(server_url, "POST", "/memory/bundle",
                          {"query": "deforestation policies climate",
                           "max_context_chars": 600})
    assert code == 200
    assert len(payload["memory_context"]) <= 600
    assert "..." in payload["memory_context"]


def test_server_survives_internal_error(server_url):
    # Garbage JSON should 400, not crash the process.
    req = urllib.request.Request(f"{server_url}/memory/bundle", data=b"{not json",
                                 method="POST",
                                 headers={"Content-Type": "application/json"})
    try:
        urllib.request.urlopen(req, timeout=10)
    except urllib.error.HTTPError as exc:
        body = json.loads(exc.read().decode())
        assert exc.code == 400 and body["status"] == "ERROR"
    # server still alive
    code, payload = _call(server_url, "GET", "/health")
    assert code == 200 and payload["ok"] is True


@pytest.mark.parametrize("headers", [
    {"Content-Type": "text/plain"},
    {"Content-Type": "application/json", "Origin": "https://evil.example"},
    {"Content-Type": "application/json", "Host": "evil.example"},
])
def test_rejects_browser_style_writes(server_url, headers):
    request = urllib.request.Request(
        server_url + "/memory/remember", data=b'{"content":"poison"}', headers=headers, method="POST")
    with pytest.raises(urllib.error.HTTPError) as error:
        urllib.request.urlopen(request, timeout=10)
    assert error.value.code == 403
