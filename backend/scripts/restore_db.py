"""Restore the production database from a backup made by backup_db.py.

This OVERWRITES the live database, so it's deliberately not fully automatic:
it lists available backups, requires you to name the one you want, and always
takes a fresh safety snapshot of whatever is live *right now* before
overwriting it — so a restore mistake is itself recoverable.

IMPORTANT: stop the backend before restoring (`docker compose -f
docker-compose.prod.yml stop backend`) so nothing is writing to the database
while it's being replaced, then start it again afterward.

Usage:
    python scripts/restore_db.py                    # lists available backups
    python scripts/restore_db.py --from ledger_persistence-20260803-070000.db
    python scripts/restore_db.py --from <file> --yes  # skip the confirmation prompt
"""

import argparse
import os
import sqlite3
import sys
from datetime import datetime, timezone
from pathlib import Path

from backup_db import _FILENAME_RE, _source_db_path  # reuse the same path/naming logic


def _list_backups(backup_dir: Path) -> list[Path]:
    if not backup_dir.exists():
        return []
    return sorted(
        (f for f in backup_dir.iterdir() if _FILENAME_RE.match(f.name)),
        key=lambda f: f.name,
    )


def _copy_db(source: Path, dest: Path) -> None:
    src_conn = sqlite3.connect(f"file:{source}?mode=ro", uri=True)
    dest_conn = sqlite3.connect(dest)
    try:
        src_conn.backup(dest_conn)
    finally:
        dest_conn.close()
        src_conn.close()


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--from", dest="from_file", help="Backup filename to restore.")
    parser.add_argument("--yes", action="store_true", help="Skip the confirmation prompt.")
    args = parser.parse_args()

    backup_dir = Path(os.environ.get("BACKUP_DIR", "./backups"))
    live_path = _source_db_path()
    available = _list_backups(backup_dir)

    if not args.from_file:
        if not available:
            print(f"No backups found in {backup_dir}.")
            return
        print(f"Available backups in {backup_dir}:")
        for f in available:
            size_kb = f.stat().st_size / 1024
            print(f"  {f.name}  ({size_kb:.1f} KB)")
        print("\nRe-run with --from <filename> to restore one of these.")
        return

    chosen = backup_dir / args.from_file
    if not chosen.exists():
        raise SystemExit(f"Backup not found: {chosen}")

    print(f"This will OVERWRITE the live database at {live_path}")
    print(f"  with the backup: {chosen}")
    if not args.yes:
        confirm = input('Type "yes" to proceed: ').strip().lower()
        if confirm != "yes":
            print("Cancelled — nothing was changed.")
            return

    # Safety snapshot of whatever is live right now, before we touch it. Uses
    # the same naming pattern as a normal backup (not a distinct suffix) so it
    # shows up in the listing and is restorable the same way as any other.
    if live_path.exists():
        stamp = datetime.now(timezone.utc).strftime("%Y%m%d-%H%M%S")
        safety = backup_dir / f"ledger_persistence-{stamp}.db"
        _copy_db(live_path, safety)
        print(f"Safety snapshot of the current live DB saved to: {safety}")

    _copy_db(chosen, live_path)
    print(f"Restored {live_path} from {chosen.name}.")
    print("Restart the backend now: docker compose -f docker-compose.prod.yml start backend")


if __name__ == "__main__":
    main()
