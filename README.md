# UniGate

Universal VPN client: a Go core (sing-box wrapper, free WARP registration, ping probe, traffic stats) with a Flutter app for Android, Windows, macOS, Linux, and iOS.

## Structure

- `core/` — Go core: FFI library for desktop, gomobile bindings for Android/iOS, universal config parser (sub-links, VLESS, VMess, Trojan, Shadowsocks, Hysteria2, TUIC, WireGuard, MTProto), automatic free WARP registration with detour chains, TCP/URLTest ping probe with jitter and packet-loss, and a sing-box config builder (routing, Auto-Pilot, Gaming Mode).
- `app/` — Flutter application: FFI/MethodChannel bridge to the core, local SQLite, FA (RTL) / EN (LTR) i18n, home/profiles/routing/WARP/gaming/stats features, Android `VpnService`, Windows system tray and system-proxy fallback.
- `scripts/` — core build helpers (`build_android_core.sh`, `build_windows_core.ps1`, `build-core.sh`).
- `.github/workflows/` — CI (Go tests incl. sing-box-tagged vet/test, Flutter analyze/test) and tag-driven releases (Android APKs + Windows portable zip + checksums).

## Status

Phase 2 (app/release): the Flutter app talks to the real core — gomobile
AAR on Android (`com.unigate.mobile.Mobile`, no reflection), `dart:ffi`
bindings to the `UniGate*` c-shared exports on desktop. Session traffic
is flushed into local daily usage on disconnect, subscriptions refresh
automatically on the configured interval, and `v*` tags build release
artifacts in CI. Zero telemetry; credentials are kept in OS secure
storage only.

Known gaps before v0.1.0 are listed in `app/README.md` (notably:
Android/Windows native builds are CI-verified only, not yet run on real
devices, and Windows TUN/Wintun elevation is untested).

## Build from source

Prerequisites: Go (see `core/go.mod`), Flutter stable, and per platform:
Android SDK/NDK + gomobile for Android; Visual Studio C++ tools + MinGW
gcc for Windows.

```sh
# Core tests
cd core && go test -race ./...

# App checks (no native core needed)
cd app && flutter pub get && flutter analyze && flutter test

# Android (builds app/android/app/libs/unigate.aar, then split APKs)
scripts/build_android_core.sh
cd app && flutter build apk --release --split-per-abi

# Windows (PowerShell; builds app/windows/unigate_core.dll; CMake installs it next to the exe)
scripts/build_windows_core.ps1
cd app; flutter build windows --release
```

Without the core AAR/DLL the app still builds for debugging and reports
structured `core_unavailable` / `dll_missing` errors; Android release
builds refuse to proceed without the AAR (override:
`-PallowMissingCore=true`).

## Release

Push a tag `vX.Y.Z`. `.github/workflows/release.yml` then:

1. builds the gomobile AAR with the sing-box tags and split-per-ABI
   release APKs (signed from `ANDROID_KEYSTORE_BASE64` etc. secrets when
   configured; debug-signed with a loud warning otherwise),
2. builds the Windows core DLL with MinGW, builds the Flutter Windows
   app, and zips the portable bundle with `unigate.dll` next to the exe,
3. publishes APKs, the zip, and `checksums.txt` (SHA-256) on a GitHub
   Release via `softprops/action-gh-release`.

Workflow files under `.github/workflows/` must be committed by the
maintainer directly — the day-to-day GitHub integration cannot write
that directory.
