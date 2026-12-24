"""Admin-only operational endpoints: backups, log viewing, health, restart.

Backup/restore logic is imported straight from scripts/backup_db.py and
scripts/restore_db.py (already solid, already what the nightly backup
container runs) rather than reimplemented here — this module is a thin API
wrapper so there is exactly one place that logic lives.
"""
import logging
import os
import shutil
import sys
import threading
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

# scripts/ isn't a package (no __init__.py) but sits next to backend/'s other
# top-level dirs on sys.path when running from backend/ as cwd (same reason
# `import models`, `import core`, etc. work) — this mirrors how
# scripts/restore_db.py itself does `from backup_db import ...`.
sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "scripts"))
from backup_db import _FILENAME_RE, _source_db_path, backup_once, prune_old_backups  # noqa: E402
from restore_db import _copy_db, _list_backups  # noqa: E402

logger = logging.getLogger(__name__)


class BackupUnavailableError(Exception):
    """Backups can't run here: the database isn't a SQLite file, or the file isn't where DATABASE_URL says."""


def _live_db_path() -> Path:
    """scripts/backup_db.py's _source_db_path, but a refusal is an exception an endpoint can turn into an HTTP error instead of
    SystemExit (a BaseException that would bypass every `except Exception` and kill the request's worker)."""
    try:
        return _source_db_path()
    except SystemExit as e:
        raise BackupUnavailableError(str(e)) from None


_START_TIME = datetime.now(timezone.utc)


def _backup_dir() -> Path:
    return Path(os.environ.get("BACKUP_DIR", "./backups"))


def _log_file() -> Path:
    return Path(os.environ.get("LOG_DIR", "./logs")) / "app.log"


# -------------------------------------------------------------------------
# Backups
# -------------------------------------------------------------------------
def list_backups() -> list[dict]:
    return [
        {"filename": f.name, "size_bytes": f.stat().st_size}
        for f in reversed(_list_backups(_backup_dir()))  # newest first
    ]


def trigger_backup() -> dict:
    try:
        dest = backup_once(_live_db_path(), _backup_dir())
    except SystemExit as e:
        raise BackupUnavailableError(str(e)) from None
    retention_days = int(os.environ.get("BACKUP_RETENTION_DAYS", "30"))
    prune_old_backups(_backup_dir(), retention_days)
    logger.info("Admin-triggered backup written: %s", dest.name)
    return {"filename": dest.name, "size_bytes": dest.stat().st_size}


def restore_backup(filename: str) -> dict:
    """Restores the live DB from `filename`, snapshotting the current live DB
    first (same safety-first behavior as scripts/restore_db.py), then
    schedules a process restart so the app picks up the swapped file — SQLite
    connections already open against the old file otherwise won't see it.
    """
    if not _FILENAME_RE.match(filename):
        raise ValueError("Invalid backup filename.")
    backup_dir = _backup_dir()
    chosen = backup_dir / filename
    if not chosen.exists():
        raise ValueError("Backup not found.")

    live_path = _live_db_path()
    safety_name = None
    if live_path.exists():
        # Backup names have one-second resolution, so a snapshot taken in the same second as another backup (even the one being
        # restored) would overwrite it. Step to the next free second instead.
        moment = datetime.now(timezone.utc)
        safety = backup_dir / f"ledger_persistence-{moment.strftime('%Y%m%d-%H%M%S')}.db"
        while safety.exists():
            moment += timedelta(seconds=1)
            safety = backup_dir / f"ledger_persistence-{moment.strftime('%Y%m%d-%H%M%S')}.db"
        _copy_db(live_path, safety)
        safety_name = safety.name

    _copy_db(chosen, live_path)
    logger.warning("Admin restored the live database from backup %s (safety snapshot: %s)",
                    filename, safety_name)
    return {"restored_from": filename, "safety_snapshot": safety_name}


# -------------------------------------------------------------------------
# Health
# -------------------------------------------------------------------------
# Plaid's free production tier before billing kicks in — see
# https://plaid.com/pricing (subject to change; this is just what to warn
# an admin about, not something Plaid itself enforces on our side).
PLAID_PRODUCTION_ITEM_FREE_LIMIT = 10


def health() -> dict:
    from core import config
    from core.database import SessionLocal
    from models.plaid_credential import PlaidCredentialModel
    from models.plaid_item import PlaidItemModel
    from models.user import UserModel

    db_ok = True
    plaid_production_items_used = 0
    try:
        db = SessionLocal()
        try:
            db.query(UserModel).count()
            # An Item's *effective* Plaid env is the env of the credential set it was created
            # with — or, for an Item on the instance env keys (credential_id NULL), PLAID_ENV
            # (see core/plaid_client.py's item_credentials).
            rows = (
                db.query(PlaidItemModel.credential_id, PlaidCredentialModel.env)
                .outerjoin(PlaidCredentialModel, PlaidCredentialModel.id == PlaidItemModel.credential_id)
                .filter(PlaidItemModel.status == "active")
                .all()
            )
            for credential_id, credential_env in rows:
                effective_env = credential_env if credential_id else config.PLAID_ENV
                if effective_env == "production":
                    plaid_production_items_used += 1
        finally:
            db.close()
    except Exception:
        db_ok = False

    try:
        db_dir = _live_db_path().parent
    except BackupUnavailableError:
        db_dir = Path(".")
    disk_path = db_dir if db_dir.exists() else Path(".")
    disk = shutil.disk_usage(disk_path)
    uptime_seconds = (datetime.now(timezone.utc) - _START_TIME).total_seconds()

    return {
        "db_ok": db_ok,
        "disk_free_bytes": disk.free,
        "disk_total_bytes": disk.total,
        "uptime_seconds": uptime_seconds,
        "plaid_production_items_used": plaid_production_items_used,
        "plaid_production_item_limit": PLAID_PRODUCTION_ITEM_FREE_LIMIT,
    }


# -------------------------------------------------------------------------
# Logs
# -------------------------------------------------------------------------
def read_recent_logs(lines: int = 200, level: str | None = None) -> list[str]:
    log_file = _log_file()
    if not log_file.exists():
        return []
    with log_file.open() as f:
        all_lines = f.readlines()
    tail = all_lines[-max(lines, 0):] if lines > 0 else []
    if level:
        needle = f" {level.upper()} "
        tail = [line for line in tail if needle in line]
    return [line.rstrip("\n") for line in tail]


# -------------------------------------------------------------------------
# Restart
# -------------------------------------------------------------------------
# Deliberately NOT a Docker-socket-based container restart — that would grant
# this container root-equivalent access to the host, a much bigger security
# tradeoff for something meant to be run by other people on their own
# servers. Instead: exit the process cleanly and let docker-compose's
# `restart: unless-stopped` policy bring it straight back up. No new
# container permissions required.
def _exit_process() -> None:
    time.sleep(0.5)  # give the in-flight HTTP response time to flush
    os._exit(0)


def restart() -> None:
    logger.warning("Admin-triggered restart requested — exiting for the container's restart policy.")
    threading.Thread(target=_exit_process, daemon=True).start()
