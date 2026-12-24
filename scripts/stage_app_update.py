#!/usr/bin/env python3
"""Stage the release APK into backend/update/ so the backend image can serve it to the app (Settings -> Update the app).

    python3 scripts/stage_app_update.py <path to prod APK> <version> [notes file]

Run it before `docker build` of the backend image, with the APK built from the same tag. The server answers `GET /api/app-update`
with the version, notes and SHA-256 in update.json; the app downloads the APK from `GET /api/app-update/apk` and checks the hash
before handing it to Android's installer.
"""
import hashlib
import json
import shutil
import sys
from pathlib import Path

if len(sys.argv) < 3:
    sys.exit(__doc__)
apk, version = Path(sys.argv[1]), sys.argv[2].lstrip("v")
notes = Path(sys.argv[3]).read_text(encoding="utf-8").strip() if len(sys.argv) > 3 else ""
dest = Path(__file__).resolve().parent.parent / "backend" / "update"
dest.mkdir(exist_ok=True)
for old in dest.glob("*"):
    if old.name != ".gitkeep":
        old.unlink()
shutil.copyfile(apk, dest / "MoneyMan.apk")
digest = hashlib.sha256((dest / "MoneyMan.apk").read_bytes()).hexdigest()
(dest / "update.json").write_text(json.dumps({"version": version, "notes": notes, "sha256": digest, "size": apk.stat().st_size}, indent=2))
print(f"staged MoneyMan {version}: {apk.stat().st_size} bytes, sha256 {digest}")
