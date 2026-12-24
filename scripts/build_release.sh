#!/usr/bin/env bash
# Build the production artifacts of the version in frontend/pubspec.yaml, from the source in this checkout, and check them. Publishes
# nothing: it prints the push and release commands for you to run.   scripts/build_release.sh [image-repo]
set -euo pipefail
cd "$(dirname "$0")/.."
REPO="${1:-ghcr.io/taisamaa/moneyman2}"
V=$(sed -n 's/^version: *\([0-9.]*\)+.*/\1/p' frontend/pubspec.yaml)
[ -n "$V" ] || { echo "no version in frontend/pubspec.yaml"; exit 1; }
[ -f "docs/releases/v$V.md" ] || { echo "write docs/releases/v$V.md first"; exit 1; }
APK=frontend/build/app/outputs/flutter-apk/app-prod-release.apk

echo "== web app $V"
rm -rf backend/web_app   # never ship an earlier build
(cd frontend && flutter build web --no-web-resources-cdn -t lib/main.dart -o ../backend/web_app)
echo "== production APK $V (the dev flavor is never released)"
(cd frontend && flutter build apk --release --flavor prod)
scripts/check_apk_signer.sh "$APK"
python3 scripts/stage_app_update.py "$APK" "v$V" "docs/releases/v$V.md"
echo "== backend image (Intel/AMD and ARM: Apple-silicon Macs, Snapdragon PCs, Raspberry Pi)"
# One tag, two platforms. Needs Docker's buildx plugin, QEMU for the ARM half (docker run --privileged --rm tonistiigi/binfmt --install arm64)
# and the containerd image store (Docker 29+ has it by default), which keeps a multi-platform image locally so it can be checked and pushed.
PLATFORMS="linux/amd64 linux/arm64"
docker buildx version >/dev/null 2>&1 || { echo "docker buildx is missing: see CONTRIBUTING.md, 'Multi-architecture image'"; exit 1; }
docker build --platform "${PLATFORMS// /,}" --provenance=false --sbom=false -t "$REPO:v$V" -t "$REPO:latest" ./backend
CHECK_PLATFORMS="$PLATFORMS" scripts/check_prod_image.sh "$REPO:v$V" "v$V"

cat <<DONE

Built and checked. To publish (after the tag v$V exists):
  docker push $REPO:v$V && docker push $REPO:latest
  mkdir -p dist && cp $APK dist/MoneyMan-$V.apk && gh release create v$V dist/MoneyMan-$V.apk --title v$V --notes-file docs/releases/v$V.md
DONE
