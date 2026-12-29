#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_DIR="$ROOT_DIR/app"
CORE_DIR="$ROOT_DIR/core"
OUT_DIR="$APP_DIR/android/app/libs"
mkdir -p "$OUT_DIR"

if ! command -v gomobile >/dev/null 2>&1; then
  echo "gomobile not found. Install: go install golang.org/x/mobile/cmd/gomobile@latest && gomobile init" >&2
  exit 1
fi

cd "$CORE_DIR"
gomobile bind \
  -tags "with_singbox with_quic with_wireguard with_utls" \
  -target=android/arm64,android/arm,android/amd64 \
  -androidapi 24 \
  -javapkg=com.unigate \
  -o "$OUT_DIR/unigate-core.aar" \
  ./mobile

echo "Wrote $OUT_DIR/unigate-core.aar"
echo "Ensure android/app/build.gradle(.kts) has: implementation(files(\"libs/unigate-core.aar\"))"
