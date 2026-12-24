#!/usr/bin/env bash
# The MoneyMan TEST WORLD: a throw-away backend on port 2224 loaded with an invented household (banks and brokerages shaped like Plaid
# leaves them) so every screen can be driven from a phone without real accounts or Plaid keys. Separate from any real instance
# and from production: its own container, its own data folder (./data-testworld, git-ignored).
#
#   scripts/test_world.sh up      build the image, start the server, load the world
#   scripts/test_world.sh reset   throw the data away and load it again (do this after every change to the seed or a migration)
#   scripts/test_world.sh reset-sandbox   the same, but empty: no simulated household, for linking real Plaid Sandbox data
#   scripts/test_world.sh down    stop and remove the container (data stays)
#   scripts/test_world.sh logs
#
# The seed scripts live in scripts/testworld/ and are mounted read-only into the test container at run time: they are not under backend/, so
# they can never be copied into the production image.
# Sign in on the phone with   admin / TestWorld!ChangeMe1   at   http://<this computer's LAN address>:2224
# What to check on each screen: docs/TEST_WORLD.md.   Real Plaid Sandbox instead of a simulated Plaid: docs/TEST_WORLD.md, "Sandbox".
set -euo pipefail
cd "$(dirname "$0")/.."
NAME=moneyman_testworld
IMAGE=moneyman-backend:testworld
DATA="$PWD/data-testworld"
PORT="${TEST_WORLD_PORT:-2224}"

up() {
  docker build -q -t "$IMAGE" ./backend >/dev/null
  mkdir -p "$DATA"
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  key_file="$DATA/.keys"
  if [ ! -f "$key_file" ]; then
    {
      echo "JWT=$(python3 -c 'import secrets;print(secrets.token_urlsafe(48))')"
      echo "ENC=$(docker run --rm "$IMAGE" python -c 'from cryptography.fernet import Fernet;print(Fernet.generate_key().decode())')"
    } > "$key_file"
  fi
  # shellcheck disable=SC1090
  . "$key_file"
  docker run -d --name "$NAME" -p "$PORT:8000" \
    -e ENV=development -e TZ="${TZ:-America/Los_Angeles}" \
    -e DATABASE_URL=sqlite:////app/data/ledger_persistence.db \
    -e JWT_SECRET_KEY="$JWT" -e APP_ENCRYPTION_KEY="$ENC" \
    -e BOOTSTRAP_ADMIN_USERNAME=admin -e BOOTSTRAP_ADMIN_PASSWORD='TestWorld!ChangeMe1' \
    -e PLAID_CLIENT_ID="${SANDBOX_CLIENT_ID:-}" -e PLAID_SECRET="${SANDBOX_SECRET:-}" -e PLAID_SECRET_ENC="${SANDBOX_SECRET_ENC:-}" -e PLAID_ENV=sandbox -e PLAID_SYNC_ENABLED=false \
    -v "$DATA:/app/data" -v "$PWD/scripts/testworld:/app/testworld:ro" "$IMAGE" uvicorn main:app --host 0.0.0.0 --port 8000 >/dev/null
  for _ in $(seq 1 60); do
    if docker exec "$NAME" python -c 'import urllib.request;urllib.request.urlopen("http://localhost:8000/api/version")' >/dev/null 2>&1; then break; fi
    sleep 1
  done
  docker exec -e TEST_WORLD_SEED="${TEST_WORLD_SEED:-}" "$NAME" python testworld/seed_test_world.py
  echo "Test world is up: http://$(hostname -I | awk '{print $1}'):$PORT   (admin / TestWorld!ChangeMe1)"
}

case "${1:-}" in
  up) up ;;
  reset)
    docker rm -f "$NAME" >/dev/null 2>&1 || true
    # the database belongs to the container's own user, so remove it from inside an image run (as root), not from here
    docker run --rm --entrypoint sh -v "$DATA:/d" "$IMAGE" -c 'rm -f /d/ledger_persistence.db*' 2>/dev/null || true
    up ;;
  reset-sandbox)  # no simulated household: an empty world to link real Plaid Sandbox data into (needs SANDBOX_CLIENT_ID / SANDBOX_SECRET)
    TEST_WORLD_SEED=none "$0" reset ;;
  down) docker rm -f "$NAME" ;;
  logs) docker logs -f "$NAME" ;;
  *) sed -n 2,13p "$0"; exit 1 ;;
esac
