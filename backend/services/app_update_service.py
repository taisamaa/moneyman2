"""The app updating itself without an app store (v0.13.1).

The release step stages the prod APK and an `update.json` into `backend/update/` (scripts/stage_app_update.py) before the Docker image is
built, so every server image carries the app that was released with it. The app asks this server (not GitHub: the repository is private,
and a phone on the home network should not need the internet to update) whether it is older than what is here, downloads the APK from
here, checks its SHA-256 and hands it to Android's installer. A server with nothing staged (a development checkout) says so.
"""
import json
import os
from pathlib import Path
from typing import Optional

UPDATE_DIR = Path(os.environ.get("APP_UPDATE_DIR") or Path(__file__).resolve().parent.parent / "update")
APK_NAME = "MoneyMan.apk"


def _dir() -> Path:
    return Path(os.environ.get("APP_UPDATE_DIR") or UPDATE_DIR)


def info() -> Optional[dict]:
    """What is staged, or None. Never raises: a missing or damaged file just means no update is offered."""
    d = _dir()
    meta, apk = d / "update.json", d / APK_NAME
    try:
        data = json.loads(meta.read_text(encoding="utf-8"))
        if not apk.is_file() or apk.stat().st_size != int(data["size"]):
            return None
        return {"version": str(data["version"]), "notes": str(data.get("notes") or ""), "sha256": str(data["sha256"]), "size": int(data["size"])}
    except Exception:
        return None


def apk_path() -> Optional[Path]:
    return _dir() / APK_NAME if info() else None
