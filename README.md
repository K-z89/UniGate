# UniGate

Universal VPN client: a Go core (sing-box wrapper, free WARP registration, ping probe, traffic stats) with a Flutter app for Android, Windows, macOS, Linux, and iOS.

## Structure

- `core/` — Go core: FFI library for desktop, gomobile bindings for Android/iOS, universal config parser (sub-links, VLESS, VMess, Trojan, Shadowsocks, Hysteria2, TUIC, WireGuard, MTProto), automatic free WARP registration with detour chains, TCP/URLTest ping probe with jitter and packet-loss, and a sing-box config builder (routing, Auto-Pilot, Gaming Mode).
- `app/` — Flutter application: FFI/MethodChannel bridge, local SQLite, FA (RTL) / EN (LTR) i18n, home/profiles/routing/WARP/gaming/stats features, Android `VpnService` and Windows TUN/Wintun integration.
- `.github/workflows/` — transparent, verifiable automated builds (Android APK, Windows installer).

## Status

Scaffolding phase. Core and app implementation lands in follow-up commits.
