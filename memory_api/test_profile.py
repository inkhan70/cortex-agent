import sqlite3
from minimemory.profile import ProfileStore

def test_profile_opt_in_and_deletion(tmp_path):
    store = ProfileStore(tmp_path)
    first = store.export()
    assert first["tracking"] is False and not store.observe("python secret-token-123")
    store.set_tracking(True)
    store.observe("python flutter secret-token-123", offline=True)
    assert {a["topic"] for a in store.export()["activity"]} == {"python", "flutter", "offline"}
    assert "secret" not in "\n".join(sqlite3.connect(tmp_path / "profile.db").iterdump())
    assert store.set_tracking(False)["activity"] == []
    assert ProfileStore(tmp_path).export()["id"] == first["id"]
    assert store.delete()["id"] != first["id"]
