#!/usr/bin/env bash
# Build the UniGate Go core as an Android AAR with gomobile:
#   app/android/app/libs/unigate.aar
# Java API: com.unigate.mobile.Mobile (see core/mobile/README.md).
#
# Requirements: Go, a JDK (javac), Android SDK, Android NDK, gomobile.
# gomobile is installed automatically if missing (set
# UNIGATE_NO_INSTALL=1 to disable). Everything else fails with an
# actionable message.
#
# Overrides: ANDROID_HOME / ANDROID_SDK_ROOT, ANDROID_NDK_HOME,
# UNIGATE_ANDROID_TARGETS (default android/arm64,android/arm,android/amd64),
# UNIGATE_ANDROID_API (default 24, the app minSdk).
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CORE_DIR="$ROOT_DIR/core"
OUT_DIR="$ROOT_DIR/app/android/app/libs"
OUT_AAR="$OUT_DIR/unigate.aar"
TARGETS="${UNIGATE_ANDROID_TARGETS:-android/arm64,android/arm,android/amd64}"
ANDROID_API="${UNIGATE_ANDROID_API:-24}"
TAGS="with_singbox with_quic with_wireguard with_utls"

fail() {
  echo "error: $*" >&2
  exit 1
}

command -v go >/dev/null 2>&1 || fail "Go not found in PATH. Install Go >= 1.26 from https://go.dev/dl/ and retry."

if ! command -v javac >/dev/null 2>&1; then
  if [ -n "${JAVA_HOME:-}" ] && [ -x "$JAVA_HOME/bin/javac" ]; then
    export PATH="$JAVA_HOME/bin:$PATH"
  else
    fail "javac (JDK) not found. Install a JDK 17+ (e.g. Temurin) or set JAVA_HOME, then retry."
  fi
fi

SDK_DIR="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [ -z "$SDK_DIR" ]; then
  for candidate in "$HOME/Android/Sdk" "$HOME/Library/Android/sdk" "/opt/android-sdk" "/usr/lib/android-sdk"; do
    if [ -d "$candidate" ]; then
      SDK_DIR="$candidate"
      break
    fi
  done
fi
[ -n "$SDK_DIR" ] && [ -d "$SDK_DIR" ] || fail "Android SDK not found. Install it (Android Studio or cmdline-tools: https://developer.android.com/studio#command-tools), then set ANDROID_HOME to the SDK directory and retry."
export ANDROID_HOME="$SDK_DIR"
export ANDROID_SDK_ROOT="$SDK_DIR"

NDK_DIR="${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}"
if [ -z "$NDK_DIR" ] && [ -d "$SDK_DIR/ndk" ]; then
  NDK_DIR="$(ls -d "$SDK_DIR"/ndk/*/ 2>/dev/null | sort -V | tail -n 1 || true)"
  NDK_DIR="${NDK_DIR%/}"
fi
if [ -z "$NDK_DIR" ] && [ -d "$SDK_DIR/ndk-bundle" ]; then
  NDK_DIR="$SDK_DIR/ndk-bundle"
fi
[ -n "$NDK_DIR" ] && [ -d "$NDK_DIR" ] || fail "Android NDK not found under $SDK_DIR. Install it with: sdkmanager \"ndk;27.0.12077973\" (or set ANDROID_NDK_HOME to an existing NDK) and retry."
export ANDROID_NDK_HOME="$NDK_DIR"

if ! command -v gomobile >/dev/null 2>&1; then
  GOPATH_BIN="$(go env GOPATH)/bin"
  if [ -x "$GOPATH_BIN/gomobile" ]; then
    export PATH="$GOPATH_BIN:$PATH"
  elif [ "${UNIGATE_NO_INSTALL:-0}" = "1" ]; then
    fail "gomobile not found and UNIGATE_NO_INSTALL=1. Install it with: go install golang.org/x/mobile/cmd/gomobile@latest"
  else
    echo "gomobile not found; installing golang.org/x/mobile/cmd/gomobile@latest ..."
    go install golang.org/x/mobile/cmd/gomobile@latest
    go install golang.org/x/mobile/cmd/gobind@latest
    export PATH="$GOPATH_BIN:$PATH"
  fi
fi
command -v gobind >/dev/null 2>&1 || export PATH="$(go env GOPATH)/bin:$PATH"

# Generated Java sources must compile regardless of locale encoding.
export JAVA_TOOL_OPTIONS="${JAVA_TOOL_OPTIONS:-} -Dfile.encoding=UTF-8"

mkdir -p "$OUT_DIR"
cd "$CORE_DIR"
echo "Building $OUT_AAR"
echo "  targets=$TARGETS androidapi=$ANDROID_API tags=\"$TAGS\""
echo "  sdk=$SDK_DIR ndk=$NDK_DIR"
gomobile bind \
  -tags "$TAGS" \
  -target="$TARGETS" \
  -androidapi "$ANDROID_API" \
  -javapkg=com.unigate \
  -ldflags="-s -w" \
  -o "$OUT_AAR" \
  ./mobile

[ -s "$OUT_AAR" ] || fail "gomobile finished but $OUT_AAR is missing or empty."
echo "Wrote $OUT_AAR ($(du -h "$OUT_AAR" | cut -f1))"
echo "Java API: com.unigate.mobile.Mobile (see core/mobile/README.md)."
echo "The app picks the AAR up automatically (android/app/build.gradle.kts)."
