import json
import sqlite3
import subprocess
import sys

from minimemory import FederatedBrain, KnowledgeGate, LocalBrain


def test_search_releases_write_lock(tmp_path):
    with FederatedBrain(tmp_path) as brain:
        brain.remember("rivers carry water", domain="nature")
        brain.retrieve("rivers", domains=["nature"])
        other = sqlite3.connect(tmp_path / "nature.db", timeout=0.2)
        with other:
            other.execute("UPDATE knowledge_items SET importance=0.6")
        other.close()


def test_domain_names_normalised_and_reloaded(tmp_path):
    with FederatedBrain(tmp_path) as brain:
        brain.remember("saffron is a spice", domain="My Cooking")
    with FederatedBrain(tmp_path) as brain:
        assert brain.health()["domains"]["my_cooking"]["count"] == 1


def test_duplicate_remember_keeps_metadata(tmp_path):
    with LocalBrain(str(tmp_path / "m.db")) as brain:
        brain.remember("blue lake", metadata={"asset": 1})
        brain.remember("blue lake")
        assert brain.recall("blue lake")[0]["metadata"] == {"asset": 1}


def test_two_negated_claims_do_not_conflict():
    assert not KnowledgeGate._heuristic_conflict("there is no water on the moon", "there is not water on the moon")
    assert KnowledgeGate._heuristic_conflict("the shop is open today", "the shop is not open today")


def _meta(version="2026-07-28"):
    return {"io.modelcontextprotocol/protocolVersion": version,
            "io.modelcontextprotocol/clientCapabilities": {}}


def test_mcp_stdio_both_eras(tmp_path):
    requests = [
        {"id": 1, "method": "server/discover", "params": {"_meta": _meta()}},
        {"id": 2, "method": "tools/call", "params": {"_meta": _meta(), "name": "memory_remember",
                                                    "arguments": {"content": "اردو یادداشت"}}},
        {"id": 3, "method": "tools/call", "params": {"_meta": _meta(), "name": "memory_search",
                                                    "arguments": {"query": "اردو"}}},
        {"id": 4, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
        {"method": "notifications/initialized"},
        {"id": 5, "method": "tools/list"},
        {"id": 6, "method": "tools/list", "params": {"_meta": _meta("1900-01-01")}},
    ]
    stdin = "".join(json.dumps({"jsonrpc": "2.0", **r}) + "\n" for r in requests) + "not json\n"
    proc = subprocess.run([sys.executable, "-m", "minimemory.mcp_server", "--root", str(tmp_path)],
                          input=stdin, capture_output=True, encoding="utf-8", timeout=60)
    replies = [json.loads(line) for line in proc.stdout.splitlines()]
    assert [r["id"] for r in replies] == [1, 2, 3, 4, 5, 6, None]
    assert replies[0]["result"]["supportedVersions"] == ["2026-07-28"]
    assert replies[2]["result"]["structuredContent"]["results"]
    assert replies[3]["result"]["protocolVersion"] == "2025-06-18"
    assert "resultType" not in replies[4]["result"]
    assert replies[5]["error"]["code"] == -32022
    assert replies[6]["error"]["code"] == -32700
