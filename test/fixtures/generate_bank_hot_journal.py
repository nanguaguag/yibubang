"""Generate a synthetic, portable SQLite hot-journal fixture (no user data).

Run manually with Python 3. The writer exits without closing an active spilled
transaction. Recovery must keep committed r1/r3 and undo r2 and its content.
SQLite's rollback journal format is shared by Android and desktop SQLite.
"""
import json
import os
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import zipfile


def state(n):
    return {"remote_chapter_id": f"r{n}", "local_chapter_id": f"c{n}"}


def write_uncommitted(path):
    db = sqlite3.connect(path)
    db.execute("PRAGMA cache_size=10")
    db.execute("PRAGMA synchronous=FULL")
    db.execute("BEGIN IMMEDIATE")
    db.execute("UPDATE Question SET title='uncommitted'")
    db.execute("INSERT INTO YkbDeltaChapter VALUES(?,?,?)", ("r2", json.dumps(state(2)), "[]"))
    os._exit(0)  # Deliberately skip close/rollback; simulate SIGKILL.


def generate():
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / "fixture.delta-pending.sqlite"
        db = sqlite3.connect(path)
        db.executescript("""
        PRAGMA journal_mode=DELETE;
        CREATE TABLE Question(id TEXT PRIMARY KEY,title TEXT);
        CREATE TABLE YkbDeltaMeta(base_hash TEXT,scope TEXT);
        CREATE TABLE YkbDeltaChapter(remote_id TEXT PRIMARY KEY,state_json TEXT,cuts_json TEXT);
        INSERT INTO YkbDeltaMeta VALUES('fixture-base','fixture-owner');
        """)
        db.executemany("INSERT INTO Question VALUES(?,?)", ((f"q{i}", "old-" * 128) for i in range(1, 2001)))
        for n in (1, 3):
            db.execute("UPDATE Question SET title=? WHERE id=?", (f"committed-{n}", f"q{n}"))
            db.execute("INSERT INTO YkbDeltaChapter VALUES(?,?,?)", (f"r{n}", json.dumps(state(n)), "[]"))
        db.commit()
        db.close()
        subprocess.run([sys.executable, __file__, "--writer", str(path)], check=True)
        journal = Path(str(path) + "-journal")
        assert journal.read_bytes()[:8] == bytes.fromhex("d9d505f920a163d7"), "not a hot journal"
        target = Path(__file__).with_name("bank_hot_journal.zip")
        with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED) as archive:
            for entry in (path, journal):
                archive.write(entry, entry.name)
        print(f"{target}: {target.stat().st_size} bytes; hot journal {journal.stat().st_size} bytes")


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "--writer":
        write_uncommitted(sys.argv[2])
    else:
        generate()
