# android

Android `VpnService` integration.

## What exists

- `app/src/main/AndroidManifest.xml` — INTERNET, foreground-service
  (specialUse), POST_NOTIFICATIONS, WAKE_LOCK permissions;
  `UniGateVpnService` declared with `BIND_VPN_SERVICE` and the
  `android.net.VpnService` intent filter.
- `app/src/main/kotlin/com/unigate/app/UniGateVpnService.kt` — TUN builder
  (172.19.0.1/30, default routes v4+v6, DNS 1.1.1.1, MTU 1280 in gaming
  mode), foreground notification with speed text and Disconnect / Switch
  actions, partial WakeLock in gaming mode, `onRevoke` teardown.
- `MainActivity.kt` — MethodChannel `unigate/core` implementing the bridge
  contract (`parseImport`, `buildConfig`, `start`, `stop`, `switchNode`,
  `status`, `probe`, `stats`, `registerWarp`). `start` requests VPN
  permission via `VpnService.prepare` and launches the service.
- `CoreEngine.kt` — reflection-based link to the gomobile class
  `unigate.core.Core`. Compiles and runs without the AAR; every call then
  fails with a structured `core_unavailable` PlatformException that Dart
  surfaces as `CoreUnavailableException`.

## Integration steps

1. Generate runners if needed (see `../README.md`), restoring the manifest
   and Kotlin files from git afterwards.
2. Build the core AAR: `../scripts/build_android_core.sh`
   (assumes the Go package is `core/mobile`; adjust if the core team
   names it differently). This writes `app/libs/unigate-core.aar`.
3. In `android/app/build.gradle.kts` add:
   `implementation(files("libs/unigate-core.aar"))`
   and set `minSdk = 24` or higher, `compileSdk` per current Flutter.
4. Confirm the gomobile-exported class/method names match `CoreEngine`
   (`unigate.core.Core` with static `parseImport`, `buildConfig`, `start`,
   `stop`, `switchNode`, `status`, `probe`, `stats`, `registerWarp`,
   `startTun(fd, config)`, `protectSocket(fd)`), or update `CoreEngine`.
   The core must call `VpnService.protect()` on outbound sockets; pass a
   protect callback into the core at `startTun` time if the exported API
   requires it — this is the main open engine-link item.
5. Notification speed updates: poll core `stats` in the service (or push
   from Dart) and call `updateSpeed(downBps, upBps)`.
6. Split tunneling: apply `settings.routing.splitTunnelApps` with
   `Builder.addDisallowedApplication` per package before `establish()`
   (not wired yet — config reaches the service as JSON; parse the list
   natively or pass it as a separate intent extra).
