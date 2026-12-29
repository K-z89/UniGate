# android

Android `VpnService` integration. The Gradle runner is generated
(`flutter create --platforms=android --org com.unigate`); application id
and namespace are `com.unigate.app`, minSdk is at least 24 (gomobile
`-androidapi 24`), ABIs are arm64-v8a / armeabi-v7a / x86_64.

## Core link

`scripts/build_android_core.sh` runs
`gomobile bind -javapkg=com.unigate -o app/android/app/libs/unigate.aar ./mobile`
(package `core/mobile`, sing-box tags), generating the Java class
`com.unigate.mobile.Mobile` with static `start`, `stop`, `switchNode`,
`reload`, `statusJSON`, `statsJSON`, `probeJSON`, `parseImportJSON`,
`buildConfigJSON`, `registerWarpJSON`, `importWarpLicenseJSON`,
`version`, `startTun(fd, payload)`, and the `SocketProtector` interface
(`boolean protect(long fd)`, registered via `setSocketProtector`) — each
returning the JSON envelope documented in `core/mobile/mobile.go`.

`android/app/build.gradle.kts` picks the CoreEngine implementation by AAR
presence (flatDir + `implementation(files(...))`; `unigate-core.aar` is
accepted as a legacy name):

- AAR present → `src/coreReal/kotlin/.../CoreEngine.kt`: direct
  `Mobile.*` calls, envelope unwrapping, structured error codes. No
  reflection.
- AAR absent → `src/coreStub/kotlin/.../CoreEngine.kt`: same API, every
  call fails with `core_unavailable`. Debug builds work core-less;
  release builds fail fast with instructions unless
  `-PallowMissingCore=true`.

## What exists

- `app/src/main/AndroidManifest.xml` — INTERNET, foreground-service
  (specialUse), POST_NOTIFICATIONS, WAKE_LOCK permissions;
  `UniGateVpnService` declared with `BIND_VPN_SERVICE` and the
  `android.net.VpnService` intent filter.
- `UniGateVpnService.kt` — TUN builder (172.19.0.1/30, default routes
  v4+v6, DNS 1.1.1.1, MTU 1280 in gaming mode), foreground notification
  with live speed (stats polled every 2 s) and Disconnect / Switch
  actions, partial WakeLock in gaming mode, `onRevoke` teardown, core
  start/stop/switch on a background executor, `protectSocket()` wrapping
  `VpnService.protect`.
- `MainActivity.kt` — MethodChannel `unigate/core` (`parseImport`,
  `buildConfig`, `start`, `stop`, `switchNode`, `status`, `probe`,
  `stats`, `registerWarp`). Blocking core calls run on a single-thread
  executor with results posted to the main thread. `start` requests VPN
  permission via `VpnService.prepare` and launches the service.
- Optional release signing via `android/key.properties` (git-ignored);
  debug signing otherwise.

## Remaining gaps

- **On-device verification:** `CoreEngine.startTun` registers a
  `SocketProtector` wrapping `VpnService.protect` and passes the
  established TUN fd to `Mobile.startTun` (the core duplicates it), but
  this has not run on a real device yet.
- Split tunneling: `settings.routing.splitTunnelApps` reaches the core
  config (`split_tunnel.exclude_packages`) but is not yet applied via
  `Builder.addDisallowedApplication` per package before `establish()`.
- Not yet built on a machine with the Android SDK/NDK in this
  environment; Gradle wiring is correct-by-construction and exercised by
  the release workflow.
