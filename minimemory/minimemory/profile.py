"""Local installation profile with opt-in, topic-only behaviour learning."""
import os, platform, re, sqlite3, sys, threading, uuid
from datetime import datetime, timezone
from pathlib import Path

# Only words from this list are ever stored, never prompt text.
TOPICS = {"language": "python dart kotlin java javascript typescript rust go swift sql bash powershell",
          "framework": "flutter react django fastapi flask nextjs vue angular firebase supabase"}

def _os_name():
    if "ANDROID_ROOT" in os.environ or sys.platform == "android":
        return "Android"
    return {"Darwin": "macOS"}.get(platform.system(), platform.system())

class ProfileStore:
    def __init__(self, root):
        folder = Path(root).expanduser()
        folder.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._db = sqlite3.connect(folder / "profile.db", check_same_thread=False)
        self._db.execute("PRAGMA secure_delete=ON")
        with self._db:  # schema version 1
            self._db.execute("CREATE TABLE IF NOT EXISTS profile(id TEXT, created TEXT, tracking INTEGER)")
            self._db.execute("CREATE TABLE IF NOT EXISTS activity(kind TEXT, topic TEXT, count INTEGER, PRIMARY KEY(kind, topic))")
            self._db.execute("PRAGMA user_version=1")
        self._ensure()

    def _ensure(self):
        with self._lock, self._db:
            if not self._db.execute("SELECT 1 FROM profile").fetchone():
                self._db.execute("INSERT INTO profile VALUES(?,?,0)",
                                 (str(uuid.uuid4()), datetime.now(timezone.utc).isoformat()))

    def export(self):
        with self._lock:
            pid, created, on = self._db.execute("SELECT * FROM profile").fetchone()
            rows = self._db.execute("SELECT kind, topic, count FROM activity ORDER BY count DESC, topic").fetchall()
        return {"id": pid, "created": created, "os": _os_name(), "tracking": bool(on),
                "activity": [{"kind": k, "topic": t, "count": c} for k, t, c in rows]}

    def set_tracking(self, enabled):
        if not isinstance(enabled, bool):
            raise ValueError("enabled must be true or false")
        with self._lock, self._db:
            self._db.execute("UPDATE profile SET tracking=?", (int(enabled),))
            if not enabled:
                self._db.execute("DELETE FROM activity")
        return self.export()

    def observe(self, text, offline=False):
        with self._lock, self._db:
            if not self._db.execute("SELECT tracking FROM profile").fetchone()[0]:
                return False
            words = set(re.findall(r"[a-z]+", str(text).lower().replace("next.js", "nextjs")))
            found = [(k, w) for k, vocab in TOPICS.items() for w in vocab.split() if w in words]
            found.append(("usage", "offline" if offline else "online"))
            self._db.executemany("INSERT INTO activity VALUES(?,?,1) ON CONFLICT(kind, topic) DO UPDATE SET count=count+1", found)
        return True

    def clear(self):
        with self._lock, self._db:
            self._db.execute("DELETE FROM activity")
        return self.export()

    def delete(self):
        """Erase the profile; a fresh one with tracking off replaces it."""
        with self._lock, self._db:
            self._db.execute("DELETE FROM activity")
            self._db.execute("DELETE FROM profile")
            self._ensure()
        return self.export()

    def close(self):
        self._db.close()
