# windows

Windows runner (generated with `flutter create --platforms=windows
--org com.unigate`) plus the desktop core link. Not yet built on a real
Windows machine in this environment; the release workflow builds it on
`windows-latest`.

## Core link

`FfiCoreBridge` (`lib/core/core_bridge.dart`) binds the Go c-shared
exports from `core/cmd/unigate-core/exports.go` via `dart:ffi`:
`UniGateStart`, `UniGateStop`, `UniGateSwitchNode`, `UniGateReload`
(unused by the app today), `UniGateStatusJSON`, `UniGateStatsJSON`,
`UniGateProbeJSON`, `UniGateParseImportJSON`, `UniGateBuildConfigJSON`,
`UniGateRegisterWarpJSON`, `UniGateImportWarpLicenseJSON`, and
`UniGateFree`. Each returns a heap-allocated JSON-envelope C string that
the bridge copies and frees with `UniGateFree`.

Library lookup: explicit path, then next to the executable
(`unigate.dll`, then `unigate_core.dll`), then the bare name via the OS
loader. Missing library → structured `dll_missing`; missing exports →
`core_unavailable` with rebuild instructions.

Build the DLL with `scripts/build_windows_core.ps1` (MinGW gcc,
`CGO_ENABLED=1`, tags `unigate_cshared unigate_desktop with_singbox
with_quic with_wireguard with_utls`) into `windows/unigate.dll`.
`windows/CMakeLists.txt` installs it next to `unigate.exe` in the bundle
when present and warns at configure time when absent. The portable
release zip is the whole `build/windows/x64/runner/Release` folder.

## Platform features

- **System tray** (`lib/platform/app_tray.dart`, tray_manager 0.5.x):
  icon + tooltip + Connect/Disconnect and Quit menu, labels from the
  active EN/FA strings, state synced from the connection provider.
  0.9.x is deliberately not used: its build hook needs GTK/X11 dev
  packages on Linux and breaks `flutter test` there.
- **System-proxy fallback** (`lib/platform/windows_system_proxy.dart`):
  real WinINET registry writes (`HKCU\...\Internet Settings`
  `ProxyEnable`/`ProxyServer`/`ProxyOverride`) via advapi32 FFI, with
  previous values snapshotted and restored on disable, plus
  `InternetSetOption` refresh and a `WM_SETTINGCHANGE` broadcast.
  Implemented and unit-guarded to Windows, but not yet wired into the
  connect flow as an automatic TUN fallback.
- SQLite uses `sqflite_common_ffi`; secure storage uses Windows
  Credential Manager via `flutter_secure_storage`.

## Remaining gaps

- TUN mode depends on the core opening Wintun (admin rights); untested
  on real Windows, as are tray and proxy behaviour.
- FFI calls are synchronous on the calling isolate; long probe/fetch
  calls can block the UI briefly.
- No installer yet — releases ship a portable zip.
