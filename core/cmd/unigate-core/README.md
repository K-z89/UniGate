# unigate-core

Desktop entrypoint: CLI test mode plus the cgo FFI surface used by the
Flutter app on Windows/Linux/macOS.

## CLI

```sh
go run ./cmd/unigate-core version
go run ./cmd/unigate-core parse 'vless://<uuid>@host:443?security=reality&pbk=...&sid=...#Node'
go run ./cmd/unigate-core fetch https://panel.example/sub/<token>
go run ./cmd/unigate-core build settings.json
go run ./cmd/unigate-core probe 'socks://127.0.0.1:1080'
go run ./cmd/unigate-core status
```

## FFI c-shared library

Build (native):

```sh
# Windows (PowerShell, needs Go + MinGW-w64 gcc on PATH):
.\scripts\build_windows_core.ps1        # -> app/windows/unigate_core.dll

# Linux / macOS / cross-compile:
scripts/build-core.sh shared            # -> core/libunigate_core.so|.dylib
GOOS=windows GOARCH=amd64 CGO_ENABLED=1 CC=x86_64-w64-mingw32-gcc \
  scripts/build-core.sh shared          # -> core/unigate_core.dll
```

Equivalent manual command:

```sh
go build -buildmode=c-shared -trimpath \
  -tags "unigate_cshared unigate_desktop with_singbox with_quic with_wireguard with_utls" \
  -ldflags="-s -w" -o unigate_core.dll ./cmd/unigate-core
```

A C compiler for the target is required (cgo): MinGW-w64
`x86_64-w64-mingw32-gcc` for Windows (native or cross), gcc/clang for
Linux/macOS. Ship the DLL next to `unigate.exe`; the Dart loader opens
`unigate_core.dll` (Windows), `libunigate_core.dylib` (macOS),
`libunigate_core.so` (Linux).

### Exported symbols (exact C signatures)

```c
char* UniGateVersion(void);
char* UniGateStart(char* payload);              // settings JSON or raw sing-box config
char* UniGateStop(void);
char* UniGateSwitchNode(char* tag);
char* UniGateReload(void);
char* UniGateStatusJSON(void);
char* UniGateStatsJSON(void);
char* UniGateProbeJSON(char* payload);          // {"mode":"tcp|gaming|real","nodes":[...]}
char* UniGateParseImportJSON(char* raw);
char* UniGateBuildConfigJSON(char* settings);
char* UniGateRegisterWarpJSON(char* accountPath);       // "" = do not persist
char* UniGateImportWarpLicenseJSON(char* accountPath, char* licenseKey);
void  UniGateFree(char* p);
```

Contract:

- Inputs are NUL-terminated UTF-8 JSON strings; `NULL` is treated as `""`.
- Every `char*` return is a heap-allocated JSON envelope
  (`{"ok":true,"data":...}` / `{"ok":false,"error":{"code","message"}}`).
  The caller **must** release it with `UniGateFree` exactly once. Never
  `free()` it from Dart/CRT — allocation happens in the Go runtime's C
  heap.
- Calls are thread-safe at the bridge level, but `UniGateStart` /
  `UniGateStop` / `UniGateReload` should be serialized by the caller and
  run off the UI thread (start can block while sing-box initializes).
- `UniGateStatsJSON` data: `{uplink_bytes, downlink_bytes, uplink_bps,
  downlink_bps, available}` — real counted bytes since start; rates are
  between consecutive calls, so poll ~1 s. `available:false` = no engine
  session yet, counters zero.
- There is deliberately no `UniGateStartTun`: on desktop sing-box creates
  the TUN interface itself (Windows: Wintun, needs admin + `wintun.dll`
  beside the exe; the config's `tun` inbound controls it). The fd-based
  API exists only in the gomobile build (`core/mobile/README.md`).
- `UniGateRegisterWarpJSON` returns account JSON containing private
  keys: store in secure storage, never log.
