#!/bin/sh
# Build UniGate core artifacts.
# Usage: build-core.sh [cli|shared|android|ios]
#   cli     native CLI binary ./core/unigate-core (with sing-box engine)
#   shared  native c-shared library in ./core (FFI surface, UniGate*):
#           libunigate_core.so / libunigate_core.dylib / unigate_core.dll
#           Cross-compile example (Windows DLL from Linux, needs mingw):
#             GOOS=windows GOARCH=amd64 CGO_ENABLED=1 \
#               CC=x86_64-w64-mingw32-gcc ./scripts/build-core.sh shared
#   android AAR via scripts/build_android_core.sh (SDK/NDK/JDK required)
#   ios     xcframework via gomobile (macOS + Xcode required)
set -eu
ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR/core"
TAGS="with_singbox with_quic with_wireguard with_utls"
case "${1:-cli}" in
  cli)
    go build -tags "$TAGS" -trimpath -o unigate-core ./cmd/unigate-core
    echo "Wrote core/unigate-core" ;;
  shared)
    GOOS_VALUE="$(go env GOOS)"
    case "$GOOS_VALUE" in
      darwin) OUT=libunigate_core.dylib ;;
      windows) OUT=unigate_core.dll ;;
      *) OUT=libunigate_core.so ;;
    esac
    if [ "$(go env CGO_ENABLED)" != "1" ]; then
      echo "error: c-shared builds need CGO_ENABLED=1 and a C compiler for GOOS=$GOOS_VALUE." >&2
      echo "Windows cross-build: GOOS=windows GOARCH=amd64 CGO_ENABLED=1 CC=x86_64-w64-mingw32-gcc $0 shared" >&2
      exit 1
    fi
    go build -buildmode=c-shared -trimpath \
      -tags "unigate_cshared unigate_desktop $TAGS" \
      -ldflags="-s -w" -o "$OUT" ./cmd/unigate-core
    echo "Wrote core/$OUT" ;;
  android)
    exec "$ROOT_DIR/scripts/build_android_core.sh" ;;
  ios)
    if [ "$(uname -s)" != "Darwin" ]; then
      echo "error: iOS xcframework builds require macOS with Xcode." >&2
      exit 1
    fi
    gomobile bind -tags "$TAGS" -target=ios -o Unigate.xcframework ./mobile
    echo "Wrote core/Unigate.xcframework" ;;
  *)
    echo "usage: $0 [cli|shared|android|ios]" >&2; exit 2 ;;
esac
