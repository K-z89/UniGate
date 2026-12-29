# unigate-core

Desktop entrypoint. CLI test mode: `parse|fetch|build|probe|status|version`.
FFI c-shared exports (`UniGateStart`, `UniGateStop`, ... `UniGateFree`) live
in `exports.go` behind tag `unigate_cshared`; build with
`-buildmode=c-shared -tags "unigate_cshared unigate_desktop with_singbox with_quic with_wireguard with_utls"`.
Returned C strings are heap-allocated JSON envelopes; free with `UniGateFree`.
