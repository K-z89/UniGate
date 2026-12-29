# windows

Windows TUN / Wintun integration. The C++ runner is not generated yet and
cannot be verified in the current environment; this file is the exact
integration checklist. Dart-side stubs live in
`lib/platform/windows_system_proxy.dart` and
`lib/platform/tray_placeholder.dart`.

## Integration steps

1. Generate the runner from `app/`:
   `flutter create --platforms=windows --org com.unigate --project-name unigate .`
   This creates `windows/CMakeLists.txt`, `windows/runner/`, etc.
2. Build the Go core DLL: `../scripts/build_windows_core.ps1`
   (assumes the Go package is `core/mobile`). It writes
   `windows/unigate_core.dll` + `unigate_core.h` via
   `go build -buildmode=c-shared`.
3. Ship the DLL next to `unigate.exe`: add to `windows/CMakeLists.txt`
   an install rule, e.g.
   `install(FILES "${CMAKE_CURRENT_SOURCE_DIR}/unigate_core.dll" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}")`
   or copy it in the release packaging step. `FfiCoreBridge`
   (`lib/core/core_bridge.dart`) loads `unigate_core.dll` by name and
   returns a structured `dll_missing` error when absent.
4. Bind FFI symbols in `FfiCoreBridge`: the c-shared exports should mirror
   the bridge contract — `ParseImport`, `BuildConfig`, `Start`, `Stop`,
   `SwitchNode`, `Status`, `Probe`, `Stats`, `RegisterWarp` — taking and
   returning JSON `char*` (free with an exported `FreeString`). Until this
   is wired, a present DLL yields a structured `ffi_not_bound` error.
5. TUN mode: core opens Wintun (`wintun.dll` shipped alongside, admin
   rights required); no Dart changes needed beyond FFI binding.
6. System-proxy fallback (no admin): implement
   `WindowsSystemProxy` by writing
   `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings`
   (`ProxyEnable`, `ProxyServer`, `ProxyOverride`) and broadcasting
   `WM_SETTINGCHANGE` / `InternetSetOption`. Restore previous values on
   stop and on crash-recovery at startup.
7. Tray: implement `TrayPlaceholder` with a native tray icon in the C++
   runner (Shell_NotifyIcon) or a plugin; menu = Connect/Disconnect,
   Quick Switch, Quit. Keep the Dart API surface as-is.
8. SQLite on Windows uses `sqflite_common_ffi` (initialized in
   `lib/main.dart`); secure storage uses Windows Credential Manager via
   `flutter_secure_storage`.
