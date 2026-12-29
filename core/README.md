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
| `bridge/` | JSON-RPC-ish API: Start/Stop/SwitchNode/Reload/Status/Probe/Stats over an `Engine` interface |
| `mobile/` | gomobile-friendly API (string JSON envelopes only) |
| `engine/singbox/` | Real sing-box runtime adapter (build-tagged, see below) |
| `cmd/unigate-core/` | CLI test mode + cgo `//export` FFI surface (tag `unigate_cshared`) |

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
without compiling sing-box; Start/SwitchNode then return a structured
`engine_unavailable` error and Real Delay returns `real_delay_unavailable`.
Parsing, config building, TCP/gaming probing and WARP registration all work
in the default build.

Note: sing-box v1.14 requires Go >= 1.26, so `go.mod` declares `go 1.26.0`.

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

# desktop c-shared library with real engine (Windows: .dll, macOS: .dylib)
go build -buildmode=c-shared \
  -tags "unigate_cshared unigate_desktop with_singbox with_quic with_wireguard with_utls" \
  -o libunigate.so ./cmd/unigate-core

# mobile (gomobile): Android .aar / Apple .xcframework
gomobile bind -tags "with_singbox with_quic with_wireguard with_utls" \
  -target=android -o unigate.aar ./mobile
```

Helper scripts live in `scripts/` at the repository root.

## CLI test mode

```sh
go run ./cmd/unigate-core parse 'vless://<uuid>@host:443?security=reality&pbk=...&sid=...#Node'
go run ./cmd/unigate-core fetch https://panel.example/sub/<token>
go run ./cmd/unigate-core build settings.json
go run ./cmd/unigate-core probe 'socks://127.0.0.1:1080'
```

## Known gaps (Phase 1)

- **Traffic stats**: bridge counters/rates are implemented and tested, but
  the sing-box adapter does not yet feed them (needs a connection tracker /
  clash-API hookup). Stats report zeros while running until wired.
- **XHTTP transport**: sing-box has no XHTTP transport (Xray-only). The
  parser accepts xhttp/splithttp URIs; the builder emits a
  `transport_unsupported` warning and generates the node without transport.
- **WARP registration** is implemented against the real Cloudflare API but
  only mock-tested here (no live registration performed in CI/dev).
- **Provider rule-set URLs** (geosite-ir/geoip-ir/geoip-private/ads) point at
  SagerNet's sing-geosite/sing-geoip rule-set branches; `download_detour`
  is used (deprecated upstream in favour of http_client, still accepted).
- **Android TUN**: config emits `include_package`/`exclude_package` and
  `stack: gvisor` for `platform: android`; the VpnService fd handoff is the
  app's job (Phase 2).
- MTProto proxies are parsed/stored separately and not part of traffic
  routing (handed to Telegram clients).
