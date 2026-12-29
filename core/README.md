# UniGate Core (Go)

Networking core for UniGate: universal config parser, sing-box config
compiler, Cloudflare WARP registration, latency probing, and the bridge API
consumed by the Flutter app (FFI c-shared on desktop, gomobile on mobile).

Zero telemetry. Secrets (keys, tokens, passwords) are never logged; the WARP
account file is persisted `0600`.

## Packages

| Package | Purpose |
|---|---|
| `parser/` | Auto-detect importer: subscription URLs (+header metadata), VLESS (Reality/Vision, ws/grpc/httpupgrade/xhttp), VMess, Trojan, Shadowsocks (SIP002 + legacy), Hysteria2, TUIC, SOCKS, HTTP, `wg://`, `tg://proxy` (separate MTProto list), WireGuard `.conf`, hardened `.zip` bundles, Clash YAML, sing-box JSON |
| `configbuilder/` | Compiles settings (manual/Auto-Pilot, routing rule-sets, WARP chain, Gaming Mode, split tunnel, TUN) into validated sing-box JSON |
| `warp/` | Free WARP registration + WARP+ license import against `api.cloudflareclient.com/v0a2158` |
| `probe/` | Concurrent TCP ping, gaming burst probe (RTT/jitter/loss), ranking, Real Delay interface |
| `bridge/` | JSON-RPC-ish API: Start/StartTun/Stop/SwitchNode/Reload/Status/Probe/Stats over an `Engine` interface; folds engine traffic totals into session counters/rates |
| `mobile/` | gomobile API (`com.unigate.mobile.Mobile`): string JSON envelopes, TUN-fd start, socket-protector callback — see `mobile/README.md` |
| `engine/singbox/` | Real sing-box runtime adapter (build-tagged, see below): Start/StartTun/Stop, selector SwitchNode, traffic counting, Real Delay |
| `cmd/unigate-core/` | CLI test mode + cgo `//export` FFI surface (tag `unigate_cshared`) — see `cmd/unigate-core/README.md` |

## sing-box integration status

**Integrated, behind a build tag.** `github.com/sagernet/sing-box v1.14.12`
is a module dependency; the adapter in `engine/singbox/` compiles only with:

```sh
go build -tags "with_singbox with_quic with_wireguard with_utls" ./...
```

- `with_singbox` — our adapter (config validation via sing-box's strict
  option parser, real Start/Stop, selector SwitchNode, ephemeral-instance
  URLTest Real Delay).
- `with_quic` — hysteria2/tuic outbounds. `with_wireguard` — WireGuard
  endpoint. `with_utls` — REALITY/uTLS fingerprints.

The default build (no tags) passes `go vet ./...` and `go test -race ./...`
without compiling sing-box; Start/StartTun/SwitchNode then return a
structured `engine_unavailable` error, Stats reports
`"available":false` with zero counters, and Real Delay returns
`real_delay_unavailable`. Parsing, config building, TCP/gaming probing
and WARP registration all work in the default build.

Note: sing-box v1.14 requires Go >= 1.26, so `go.mod` declares `go 1.26.0`.

### Traffic stats

The adapter registers sing-box's `trafficcontrol.Manager` as a router
connection tracker before starting each instance, so every routed TCP
connection, UDP packet connection and TUN flow is counted (uplink =
bytes read from local apps, downlink = bytes written back). The bridge
folds instance totals into session counters (reset on each start,
retained after stop, restart-safe) and computes per-second rates
between consecutive Stats calls — poll ~1 s. Verified by an integration
test that pushes a real HTTP echo through a mixed inbound and asserts
counted bytes (`engine/singbox/adapter_test.go`).

### Android TUN

`mobile.StartTun(fd, payload)` runs sing-box on the app's VpnService fd
(duplicated by the core) via a minimal `adapter.PlatformInterface`;
`mobile.SetSocketProtector` wires `VpnService.protect` into sing-box's
auto-detect-interface dial control. Routes/per-app rules belong to
`VpnService.Builder`. Full contract: `mobile/README.md`. On desktop,
sing-box creates the TUN itself (Windows Wintun / Linux / macOS utun).

### WireGuard endpoint vs outbound

Modern sing-box represents WireGuard as an **endpoint**
(`endpoints: [{type: wireguard, detour: ...}]`); the legacy outbound form
was removed in 1.13. The builder therefore emits endpoints for WireGuard
nodes and for the WARP chain (`detour` = active proxy tag). Endpoint tags
are valid selector/route targets. Built configs are verified against
sing-box's own option parser in `engine/singbox/adapter_test.go`.

## Build

```sh
# default (no engine): parse/build/probe/warp + CLI
go build ./...

# Android AAR -> app/android/app/libs/unigate.aar (SDK/NDK/JDK required)
../scripts/build_android_core.sh

# Windows DLL -> app/windows/unigate_core.dll (Go + MinGW-w64 gcc)
..\scripts\build_windows_core.ps1

# native c-shared / CLI / cross-compile helper
../scripts/build-core.sh [cli|shared|android|ios]
```

Manual equivalents are documented in `mobile/README.md` (gomobile) and
`cmd/unigate-core/README.md` (c-shared, exact C signatures). Note: on
machines with a small `/tmp` (containers), export `TMPDIR` to a roomy
directory before c-shared/AAR builds — sing-box compilation needs more
than a few hundred MB of build scratch space.

## CLI test mode

```sh
go run ./cmd/unigate-core parse 'vless://<uuid>@host:443?security=reality&pbk=...&sid=...#Node'
go run ./cmd/unigate-core fetch https://panel.example/sub/<token>
go run ./cmd/unigate-core build settings.json
go run ./cmd/unigate-core probe 'socks://127.0.0.1:1080'
```

## Known gaps

- **XHTTP transport**: sing-box has no XHTTP transport (Xray-only). The
  parser accepts xhttp/splithttp URIs; the builder emits a
  `transport_unsupported` warning and generates the node without transport.
- **WARP registration** is implemented against the real Cloudflare API but
  only mock-tested here (no live registration performed in CI/dev).
- **Provider rule-set URLs** (geosite-ir/geoip-ir/geoip-private/ads) point at
  SagerNet's sing-geosite/sing-geoip rule-set branches; `download_detour`
  is used (deprecated upstream in favour of http_client, still accepted).
- **Android platform extras**: no default-interface monitor feed from
  ConnectivityManager, no connection-owner/package lookup, no Wi-Fi state
  (all return unsupported/false in the platform interface). Interface
  changes rely on sing-box's netlink monitor; per-app split tunnel is
  enforced by `VpnService.Builder`, not by sing-box package rules.
- **TUN reload**: `Reload` after `StartTun` returns
  `tun_reload_unsupported`; stop and start again with a fresh fd.
- MTProto proxies are parsed/stored separately and not part of traffic
  routing (handed to Telegram clients).
