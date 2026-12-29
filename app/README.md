# UniGate App (Flutter)

Flutter client for Android, Windows, macOS, Linux, and iOS.

## Layout

- `lib/main.dart` — ProviderScope, Material 3 light/dark/system themes,
  EN/FA locales (FA is RTL), bottom navigation Home / Profiles / Settings,
  Windows tray wiring.
- `lib/l10n/app_strings.dart` — hand-rolled localization (no gen-l10n
  codegen), EN/FA maps with parity tests.
- `lib/core/` — models, SQLite (sqflite; FFI factory on desktop),
  secure-storage wrapper, `CoreBridge` (MethodChannel `unigate/core` on
  Android/iOS; real `dart:ffi` bindings to the `UniGate*` c-shared
  exports on desktop), clipboard import classification, log redaction,
  traffic aggregation + session flush tracker, subscription auto-update
  scheduler, Riverpod providers.
- `lib/features/home|profiles|settings/` — screens. Routing, WARP and
  Gaming settings live as sections of the Settings screen.
- `lib/platform/` — Windows system-proxy fallback (real WinINET registry
  writes via FFI, previous values restored on disable) and the system
  tray (`tray_manager` 0.5.x; Connect/Disconnect + Quit menu).
- `android/` — generated runner plus manifest, `UniGateVpnService`,
  `MainActivity` MethodChannel wiring, and `CoreEngine` in two source
  sets: `src/coreReal` (direct `com.unigate.mobile.Mobile` gomobile
  calls, compiled when `android/app/libs/unigate.aar` exists) and
  `src/coreStub` (compile-safe `core_unavailable` stub for core-less
  debug builds). See `android/README.md`.
- `windows/` — generated runner; CMake installs `unigate.dll` /
  `unigate_core.dll` next to the exe when present. See
  `windows/README.md`.
- `assets/` — tray icon (`.ico` / `.png`).

## Behaviour notes

- **Traffic:** core counters are cumulative per engine run. On disconnect
  (and before a profile switch restart) the unflushed delta is written to
  `usage_daily` exactly once (`SessionTrafficTracker`); today / last-7-days
  / total aggregation adds only unflushed session bytes on top of stored
  rows, so nothing double-counts.
- **Subscription auto-update:** a scheduler armed from the stored
  `subscriptionUpdateHours` setting (provider `profile-update-interval`
  hints override per profile) refreshes due subscriptions through the
  core and re-arms; changing the setting cancels and reschedules it.
  Last-refresh timestamps live in `profiles.updated_at` (DB v2).
- **Core JSON contract:** every core call returns the envelope
  `{"ok":bool,"data":...}` / `{"ok":false,"error":{"code","message"}}`.
  Dart unwraps it in `core_bridge.dart` and translates the core's
  snake_case payloads (stats, status, probe, import, build-config).
  Connect builds `configbuilder.Settings` JSON by re-parsing the stored
  node raw config through the core, so no protocol fields are lost.

## Build from source

```sh
flutter pub get
flutter analyze
flutter test
```

Android (needs Go + gomobile + Android NDK):

```sh
../scripts/build_android_core.sh   # writes android/app/libs/unigate.aar
flutter build apk --release --split-per-abi
```

Release builds fail fast with instructions when the AAR is missing
(`-PallowMissingCore=true` overrides). Optional release signing:
`android/key.properties` with `keyAlias`, `keyPassword`, `storeFile`,
`storePassword` (git-ignored; CI writes it from secrets).

Windows (needs Visual Studio C++ tools + MinGW gcc):

```powershell
../scripts/build_windows_core.ps1  # writes windows/unigate_core.dll
flutter build windows --release    # bundle: build/windows/x64/runner/Release
```

The DLL must sit next to `unigate.exe`; without it the app reports a
structured `dll_missing` error. `unigate_core.dll` is also accepted.

Releases are tag-driven; see the root README and
`.github/workflows/release.yml`.

## Remaining gaps before v0.1.0

- **Android on-device verification:** the `VpnService` TUN fd and a
  `VpnService.protect` socket protector are handed to the core
  (`Mobile.startTun` / `Mobile.setSocketProtector`), but no Android
  SDK/NDK/device was available in the dev environment, so the AAR build
  and on-device tunnel are CI/first-device verified only.
- **Windows TUN/Wintun:** the core DLL is loaded and driven over FFI, but
  TUN elevation/Wintun behaviour and the tray/proxy code have not been
  exercised on a real Windows machine yet (no Windows in the dev
  environment). System-proxy fallback is implemented but not yet wired
  into the connect flow as an automatic fallback.
- **Desktop FFI calls are synchronous** on the calling isolate (probe and
  subscription fetch can block the UI briefly); Android offloads to a
  background executor.
- Split-tunnel app selection is passed to the core config but not applied
  to the Android `VpnService.Builder` per-package lists yet.
- iOS/macOS/Linux runners are not generated/wired to the core yet.

## Rules

- Zero telemetry.
- Credentials / private keys only in `flutter_secure_storage`; SQLite
  holds metadata and secret-key references only.
- Diagnostics logs are redacted on insert and on export
  (`lib/core/log_redact.dart`). Never log raw configs or secrets.
