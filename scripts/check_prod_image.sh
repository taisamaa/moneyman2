#!/usr/bin/env bash
# Fails unless a built backend image is a clean PRODUCTION image for one version:  scripts/check_prod_image.sh <image> <vX.Y.Z>
#   1. nothing in /app but the server's run-time files (no tests, dev requirements, test-world or sandbox scripts, databases, logs, env files)
#   2. the web app and the staged APK are both from this version
#   3. it boots as production and serves that version, with the web app at /
# Run it after `docker build` and before `docker push`. scripts/build_release.sh and the Jenkins release stage both do.
# A multi-architecture image is checked once per platform: CHECK_PLATFORMS="linux/amd64 linux/arm64" (build_release.sh sets it). Unset, it
# checks the platform this machine runs natively.
set -euo pipefail
[ $# -eq 2 ] || { sed -n 2,9p "$0"; exit 2; }
IMAGE=$1
V=${2#v}

check_platform() {
PLATFORM_ARGS=()
[ -z "$1" ] || { PLATFORM_ARGS=(--platform "$1"); echo "== $1"; }
docker run --rm -i ${PLATFORM_ARGS[@]+"${PLATFORM_ARGS[@]}"} --entrypoint python "$IMAGE" - "$V" <<'PY'
import hashlib, json, os, sys
version, bad = sys.argv[1], []
os.chdir("/app")
allowed = {"main.py", "__init__.py", "requirements.txt", "alembic.ini", "alembic", "api", "core", "models", "routers", "schemas", "services",
           "static_data", "statement_reader", "docker-entrypoint.sh", "update", "web_app", "scripts"}
bad += [f"unexpected in /app: {n}" for n in sorted(set(os.listdir(".")) - allowed)]
if os.path.isdir("scripts"):
    bad += [f"unexpected script: {n}" for n in sorted(set(os.listdir("scripts")) - {"backup_db.py", "restore_db.py", "seed_anchor_prices.py", "encrypt_plaid_secret.py"})]
for root, dirs, files in os.walk("."):
    for n in dirs:
        if n in ("tests", "test", "__pycache__", ".pytest_cache", ".ruff_cache", "testworld") and not root.startswith("./web_app"):
            bad.append(f"development folder: {root}/{n}")
    for n in files:
        if n.endswith((".db", ".log", ".pyc", ".jks", ".keystore", ".pem")) or n.startswith((".env", ".coverage", "test_", "seed_test_world", "seed_plaid_sandbox")):
            bad.append(f"development or private file: {root}/{n}")
try:
    web = json.load(open("web_app/version.json"))["version"]
    if web != version:
        bad.append(f"web app is version {web}, not {version}: rebuild it from this source")
except OSError:
    bad.append("no web app (web_app/version.json)")
try:
    info = json.load(open("update/update.json"))
    if info["version"] != version:
        bad.append(f"staged APK is version {info['version']}, not {version}")
    elif hashlib.sha256(open("update/MoneyMan.apk", "rb").read()).hexdigest() != info["sha256"]:
        bad.append("staged APK does not match the hash in update.json")
except OSError:
    bad.append("no staged APK (update/update.json and update/MoneyMan.apk): run scripts/stage_app_update.py")
for line in bad[:40]:
    print("  FAIL", line)
if bad:
    sys.exit(f"{len(bad)} problem(s): this is not a clean production image for {version}")
print(f"  contents ok: only run-time files; web app and APK are {version}")
PY

NAME="mm-image-check-$$"
trap 'docker rm -f "$NAME" >/dev/null 2>&1 || true' EXIT
rand() { head -c 48 /dev/urandom | base64 | tr -d '\n=+/'; }
docker run -d ${PLATFORM_ARGS[@]+"${PLATFORM_ARGS[@]}"} --name "$NAME" -e ENV=production -e JWT_SECRET_KEY="$(rand)" -e APP_ENCRYPTION_KEY="$(head -c 32 /dev/urandom | base64 | tr '+/' '-_')" \
  -e DATABASE_URL=sqlite:////app/data/check.db -e BOOTSTRAP_ADMIN_USERNAME=check -e BOOTSTRAP_ADMIN_PASSWORD="Check!$(rand | head -c 20)" \
  "$IMAGE" uvicorn main:app --host 0.0.0.0 --port 8000 >/dev/null
if ! docker exec -i "$NAME" python - "$V" <<'PY'
import json, sys, time, urllib.request
version = sys.argv[1]
for _ in range(90):
    try:
        info = json.load(urllib.request.urlopen("http://localhost:8000/api/version", timeout=2))
        break
    except Exception:
        time.sleep(1)
else:
    sys.exit("  FAIL the server did not start")
if info["app_version"] != version or info["env"] != "production":
    sys.exit(f"  FAIL /api/version says {info['app_version']} / {info['env']}, expected {version} / production")
if b"flutter" not in urllib.request.urlopen("http://localhost:8000/").read():
    sys.exit("  FAIL the web app is not served at /")
print(f"  boots ok: production, version {version}, web app served at /")
PY
then
  docker logs "$NAME" 2>&1 | tail -20
  exit 1
fi
docker rm -f "$NAME" >/dev/null 2>&1 || true
}

if [ -n "${CHECK_PLATFORMS:-}" ]; then
  for P in $CHECK_PLATFORMS; do check_platform "$P"; done
else
  check_platform ""
fi
echo "$IMAGE is a clean production image for $V."
