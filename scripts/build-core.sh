#!/bin/sh
# Build UniGate core artifacts. Usage: build-core.sh [cli|shared|android|ios]
set -eu
cd "$(dirname "$0")/../core"
TAGS="with_singbox with_quic with_wireguard with_utls"
case "${1:-cli}" in
  cli)
    go build -tags "$TAGS" -o unigate-core ./cmd/unigate-core ;;
  shared)
    case "$(uname -s)" in
      Darwin) OUT=libunigate.dylib ;;
      MINGW*|MSYS*|CYGWIN*) OUT=unigate.dll ;;
      *) OUT=libunigate.so ;;
    esac
    go build -buildmode=c-shared -tags "unigate_cshared unigate_desktop $TAGS" \
      -o "$OUT" ./cmd/unigate-core ;;
  android)
    gomobile bind -tags "$TAGS" -target=android -o unigate.aar ./mobile ;;
  ios)
    gomobile bind -tags "$TAGS" -target=ios -o Unigate.xcframework ./mobile ;;
  *)
    echo "usage: $0 [cli|shared|android|ios]" >&2; exit 2 ;;
esac
