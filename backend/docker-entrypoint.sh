#!/bin/sh
# Start the server as an unprivileged user (v0.13.5). The container still starts as root only long enough to hand the folders
# the app writes to (database, backups, logs, update files) to that user, which is what lets an existing install, whose bind-mounted
# folders are owned by root, upgrade without any manual chown. Then it drops privileges and runs the command.
#
# MONEYMAN_RUN_AS_ROOT=1 skips all of it and runs as root, the way earlier releases did.
set -e

if [ "$(id -u)" != "0" ] || [ "${MONEYMAN_RUN_AS_ROOT:-0}" = "1" ]; then
    exec "$@"
fi

APP_UID=10001
APP_GID=10001

db_dir=""
case "${DATABASE_URL:-}" in
    sqlite:///*) db_path="${DATABASE_URL#sqlite:///}"; db_dir="$(dirname "$db_path")" ;;
esac

for dir in "$db_dir" "${BACKUP_DIR:-/app/backups}" "${LOG_DIR:-/app/logs}" "${APP_UPDATE_DIR:-/app/update}" /app/data; do
    [ -n "$dir" ] || continue
    mkdir -p "$dir" 2>/dev/null || true
    # Only walk the tree when the top folder isn't already ours (a big backups folder shouldn't be re-chowned on every start).
    # A read-only mount (the backup service mounts data read-only) can't be changed and doesn't need to be.
    if [ "$(stat -c %u "$dir" 2>/dev/null)" != "$APP_UID" ]; then
        chown -R "$APP_UID:$APP_GID" "$dir" 2>/dev/null || true
    fi
done

exec setpriv --reuid="$APP_UID" --regid="$APP_GID" --clear-groups "$@"
