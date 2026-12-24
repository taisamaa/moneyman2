#!/usr/bin/env bash
# Fails unless the APK is signed with the key the released app is signed with:  scripts/check_apk_signer.sh <apk>
# A phone only installs an update signed with the same key as the app it has. Without android/key.properties a release is signed with the
# DEBUG key of the machine that builds it, so a build from another machine (or a CI agent) would be an update no phone can install.
# scripts/release_signer.sha256 holds that certificate's fingerprint (public, not a secret). Change it only when the key changes on purpose.
set -euo pipefail
[ $# -eq 1 ] || { sed -n 2,5p "$0"; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd)
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$(sed -n 's/^sdk\.dir=//p' "$HERE/../frontend/android/local.properties" 2>/dev/null)}}"
APKSIGNER=$(ls "$SDK"/build-tools/*/apksigner 2>/dev/null | sort -V | tail -1)
[ -n "$APKSIGNER" ] || { echo "apksigner not found: set ANDROID_HOME"; exit 1; }
WANT=$(tr -d '[:space:]' < "$HERE/release_signer.sha256")
GOT=$("$APKSIGNER" verify --print-certs "$1" | sed -n 's/.*certificate SHA-256 digest: *//p' | head -1)
if [ "$GOT" != "$WANT" ]; then
  echo "  FAIL $1 is signed by $GOT, but released apps are signed by $WANT: phones could not install it"
  exit 1
fi
echo "  signer ok: same key as the released app"
