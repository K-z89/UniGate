# mobile

gomobile-friendly API surface for the UniGate core. Every function takes
and returns strings containing a JSON envelope:

```json
{"ok": true,  "data": {...}}
{"ok": false, "error": {"code": "...", "message": "..."}}
```

The sing-box engine is linked automatically in gomobile builds (build
tags `with_singbox with_quic with_wireguard with_utls`, see
`engine_singbox.go`). In a build without those tags, Start/StartTun/
SwitchNode return `{"ok":false,"error":{"code":"engine_unavailable",...}}`
and StatsJSON reports `"available":false` with zero counters; parsing,
config building, probing and WARP registration still work.

## Build (Android AAR)

```sh
scripts/build_android_core.sh
# -> app/android/app/libs/unigate.aar
```

Requirements: Go >= 1.26, JDK 17+ (`javac`), Android SDK
(`ANDROID_HOME`), Android NDK (`ANDROID_NDK_HOME` or `$ANDROID_HOME/ndk/*`).
gomobile/gobind are installed automatically if missing. The script fails
with an actionable message for each missing prerequisite. Equivalent
manual command:

```sh
cd core
gomobile bind -tags "with_singbox with_quic with_wireguard with_utls" \
  -target=android/arm64,android/arm,android/amd64 \
  -androidapi 24 -javapkg=com.unigate -ldflags="-s -w" \
  -o ../app/android/app/libs/unigate.aar ./mobile
```

## Java API (exact names)

Class **`com.unigate.mobile.Mobile`**, all methods `public static`,
all return the JSON envelope `String` above:

```java
String Mobile.version()
String Mobile.start(String payloadJSON)          // settings JSON or raw sing-box config
String Mobile.startTun(long fd, String payloadJSON)
String Mobile.stop()
String Mobile.switchNode(String tag)
String Mobile.reload()
String Mobile.statusJSON()
String Mobile.statsJSON()
String Mobile.probeJSON(String payloadJSON)      // {"mode":"tcp|gaming|real","nodes":[...]}
String Mobile.parseImportJSON(String raw)
String Mobile.buildConfigJSON(String settingsJSON)
String Mobile.registerWarpJSON(String accountPath)        // "" = do not persist
String Mobile.importWarpLicenseJSON(String accountPath, String licenseKey)
String Mobile.setSocketProtector(SocketProtector protector)
String Mobile.clearSocketProtector()
```

Interface **`com.unigate.mobile.SocketProtector`** (implemented by the
app, called from Go on dialer threads):

```java
public interface SocketProtector {
    boolean protect(long fd);
}
```

Kotlin wiring sketch:

```kotlin
import com.unigate.mobile.Mobile
import com.unigate.mobile.SocketProtector

// In UniGateVpnService, before starting:
Mobile.setSocketProtector(object : SocketProtector {
    override fun protect(fd: Long): Boolean = this@UniGateVpnService.protect(fd.toInt())
})
val pfd = builder.establish() ?: error("VPN permission denied")
val envelope = Mobile.startTun(pfd.fd.toLong(), configJson)  // core dups the fd
pfd.close()  // safe: the core owns its duplicate now
// ... later:
Mobile.stop()
Mobile.clearSocketProtector()
```

### Android TUN contract

- `startTun` requires a config containing a `tun` inbound (the builder
  emits one for `platform:"android"` settings; raw configs must include
  it). Address/MTU/stack come from the config; **routes, DNS servers and
  per-app include/exclude rules are whatever the app set on
  `VpnService.Builder`** — sing-box cannot change them after `establish()`.
  Keep Builder address/MTU/routes consistent with the config
  (default builder TUN address `172.19.0.1/30`, MTU 9000 on Android).
- The fd is duplicated by the core; close the `ParcelFileDescriptor`
  after `startTun` returns.
- Register a `SocketProtector` (above) so outbound sockets bypass the
  tunnel, **or** exclude the app's own package via
  `builder.addDisallowedApplication(packageName)`. One of the two is
  required, otherwise outbound traffic loops into the TUN. With a
  protector registered the core forces `route.auto_detect_interface=true`
  so sing-box invokes it for every outbound dial.
- `reload()` is not supported for TUN sessions
  (`tun_reload_unsupported`): `stop()` then `startTun` with a fresh fd.
- `start()` (no fd) runs the mixed inbound only on Android — useful for
  testing, not a system VPN. A `tun` inbound without `startTun` will fail
  to open (no permission), by design.

### Stats

`statsJSON` data: `{uplink_bytes, downlink_bytes, uplink_bps,
downlink_bps, available}`. Counters are real bytes counted by sing-box's
connection tracker on every routed TCP/UDP/TUN flow since the last
start; rates are computed between consecutive `statsJSON` calls, so poll
at a steady interval (e.g. 1 s). `available:false` means no
traffic-counting engine session has run yet (counters honestly zero).

### Secrets

`registerWarpJSON`/`importWarpLicenseJSON` return account JSON containing
private keys. Store it in app-private secure storage; never log it.
Zero telemetry: the core makes no network calls except the ones the
config/probe/WARP registration explicitly request.
