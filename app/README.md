# UniGate App (Flutter)

Flutter client for Android, Windows, macOS, Linux, and iOS.

## Layout

- `lib/main.dart` — ProviderScope, Material 3 light/dark/system themes,
  EN/FA locales (FA is RTL), bottom navigation Home / Profiles / Settings.
- `lib/l10n/app_strings.dart` — hand-rolled localization (no gen-l10n
  codegen), EN/FA maps with parity tests.
- `lib/core/` — models, SQLite (sqflite; FFI factory on desktop),
  secure-storage wrapper, `CoreBridge` (MethodChannel `unigate/core` on
  Android/iOS, FFI stub on desktop), clipboard import classification,
  log redaction, traffic aggregation, Riverpod providers.
- `lib/features/home|profiles|settings/` — screens. Routing, WARP and
  Gaming settings live as sections of the Settings screen.
- `lib/platform/` — Windows system-proxy fallback stub and tray
  placeholder (documented, not implemented).
- `android/` — manifest, `UniGateVpnService`, `MainActivity` MethodChannel
  wiring, `CoreEngine` reflection stub (compiles without the gomobile AAR).
- `windows/` — integration notes; build the core DLL with
  `scripts/build_windows_core.ps1`.
- `scripts/` — `build_android_core.sh` (gomobile bind),
  `build_windows_core.ps1` (c-shared DLL).

## First build

The platform runner folders are not generated yet. From `app/`:

```sh
flutter create --platforms=android,windows,macos,linux,ios \
  --org com.unigate --project-name unigate .
flutter pub get
flutter analyze
flutter test
```

`flutter create` may overwrite `android/app/src/main/AndroidManifest.xml`
and `MainActivity.kt` — restore the versions from git after running it,
then add the core AAR (see `android/README.md`).

## Rules

- Zero telemetry.
- Credentials / private keys only in `flutter_secure_storage`; SQLite
  holds metadata and secret-key references only.
- Diagnostics logs are redacted on insert and on export
  (`lib/core/log_redact.dart`). Never log raw configs or secrets.
