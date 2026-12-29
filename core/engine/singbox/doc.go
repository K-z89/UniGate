// Package singbox adapts the real sing-box runtime to bridge.Engine.
//
// The adapter lives behind the with_singbox build tag so the default build
// (parsing, config building, probing, WARP registration) stays light and
// `go test -race ./...` passes without compiling sing-box. A production
// build links it with:
//
//	go build -tags "with_singbox with_quic with_wireguard with_utls" ./...
//
// with_quic enables hysteria2/tuic, with_wireguard the WireGuard endpoint,
// with_utls REALITY/uTLS fingerprints.
package singbox

// Available reports whether the sing-box adapter is compiled in. The real
// implementation (adapter.go, build tag with_singbox) sets it via init.
var Available = false

// BuildTags is the tag set a production build should use.
const BuildTags = "with_singbox with_quic with_wireguard with_utls"
