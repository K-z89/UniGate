# UniGate

Universal VPN client: a Go core (sing-box wrapper, free WARP registration, ping probe, traffic stats) with a Flutter app for Android, Windows, macOS, Linux, and iOS.

## Structure

- `core/` — Go core: FFI library for desktop, gomobile bindings for Android/iOS, universal config parser (sub-links, VLESS, VMess, Trojan, Shadowsocks, Hysteria2, TUIC, WireGuard, MTProto), automatic free WARP registration with detour chains, TCP/URLTest ping probe with jitter and packet-loss, and a sing-box config builder (routing, Auto-Pilot, Gaming Mode).
- `app/` — Flutter application: FFI/MethodChannel bridge, local SQLite, FA (RTL) / EN (LTR) i18n, home/profiles/routing/WARP/gaming/stats features, Android `VpnService` and Windows TUN/Wintun integration.
- `.github/workflows/` — transparent, verifiable automated builds (Android APK, Windows installer).

## Status

Phase 1 MVP: Go core (universal parser, sing-box config compiler with WARP
detour chain and Gaming Mode, probe engine, bridge/mobile/FFI APIs) and
Flutter app (Riverpod, SQLite, EN/FA) implemented with unit tests.
Zero telemetry; credentials are kept in OS secure storage only.

Build helpers live in `scripts/` (`build_android_core.sh`,
`build_windows_core.ps1`, `build-core.sh`). CI runs Go race tests plus
Flutter analyze/test (`.github/workflows/ci.yml`).
