"""Automated backup of the production SQLite database.

Uses SQLite's own online-backup API (sqlite3.Connection.backup) rather than a
plain file copy — copying a live SQLite file with `cp` risks capturing it
mid-write and producing a corrupted backup. The backup API is safe to run
against a database that's actively being read/written by the app.

Usage:
    python scripts/backup_db.py            # one backup pass, then exit
    python scripts/backup_db.py --loop      # backup once, then every 24h, forever
                                             # (what the docker-compose backup
                                             # service runs)

Env vars:
    DATABASE_URL          Same as the app — where the live DB is. Only
                           sqlite:/// URLs are supported (the only kind this
                           app uses).
    BACKUP_DIR             Where to write backups. Default: ./backups
    BACKUP_RETENTION_DAYS  Prune backups older than this many days. Default: 30

Restoring: see restore_db.py in this same directory.
"""

import argparse
import os
import re
import sqlite3
import sys
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

_FILENAME_RE = re.compile(r"^ledger_persistence-(\d{8}-\d{6})\.db$")


def _source_db_path() -> Path:
    url = os.environ.get("DATABASE_URL", "sqlite:///./ledger_persistence.db")
    if not url.startswith("sqlite:///"):
        raise SystemExit(f"backup_db.py only supports sqlite:/// URLs, got: {url}")
    # sqlite:////absolute/path -> /absolute/path ; sqlite:///relative -> relative
    path = url[len("sqlite:///"):]
    return Path(path)


def backup_once(source: Path, backup_dir: Path) -> Path:
    if not source.exists():
        raise SystemExit(f"Source database not found: {source}")
    backup_dir.mkdir(parents=True, exist_ok=True)

    stamp = datetime.now(timezone.utc).strftime("%Y%m%d-%H%M%S")
    dest = backup_dir / f"ledger_persistence-{stamp}.db"

    src_conn = sqlite3.connect(f"file:{source}?mode=ro", uri=True)
    dest_conn = sqlite3.connect(dest)
    try:
        src_conn.backup(dest_conn)
    finally:
        dest_conn.close()
        src_conn.close()

    return dest


def prune_old_backups(backup_dir: Path, retention_days: int) -> list[Path]:
    if not backup_dir.exists():
        return []
    cutoff = datetime.now(timezone.utc) - timedelta(days=retention_days)
    removed = []
    for f in backup_dir.iterdir():
        m = _FILENAME_RE.match(f.name)
        if not m:
            continue  # ignore anything not matching our own naming scheme
        stamp = datetime.strptime(m.group(1), "%Y%m%d-%H%M%S").replace(tzinfo=timezone.utc)
        if stamp < cutoff:
            f.unlink()
            removed.append(f)
    return removed


def run_once() -> None:
    source = _source_db_path()
    backup_dir = Path(os.environ.get("BACKUP_DIR", "./backups"))
    retention_days = int(os.environ.get("BACKUP_RETENTION_DAYS", "30"))

    dest = backup_once(source, backup_dir)
    size_kb = dest.stat().st_size / 1024
    print(f"[backup] wrote {dest} ({size_kb:.1f} KB)")

    removed = prune_old_backups(backup_dir, retention_days)
    if removed:
        print(f"[backup] pruned {len(removed)} backup(s) older than {retention_days}d: "
              f"{', '.join(f.name for f in removed)}")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--loop", action="store_true",
                         help="Run forever: backup now, then every 24h.")
    args = parser.parse_args()

    if not args.loop:
        run_once()
        return

    while True:
        try:
            run_once()
        except Exception as e:  # keep the loop alive across a transient failure
            print(f"[backup] FAILED: {e}", file=sys.stderr)
        time.sleep(24 * 60 * 60)


if __name__ == "__main__":
    main()
