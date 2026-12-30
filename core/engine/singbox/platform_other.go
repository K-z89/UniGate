//go:build with_singbox && !android && !linux

package singbox

import (
	"fmt"
	"runtime"

	"github.com/sagernet/sing-box/adapter"

	"github.com/Mrzinex/UniGate/core/bridge"
)

// newTunPlatform is unsupported off Android/Linux: desktop platforms let
// sing-box create the TUN interface itself via Engine.Start.
func newTunPlatform(int, bridge.SocketProtector) (adapter.PlatformInterface, error) {
	return nil, fmt.Errorf("tun fd handoff is not supported on %s; use Start (sing-box creates the TUN interface)", runtime.GOOS)
}

// newProtectorPlatform is a no-op off Android/Linux: there is no
// VpnService-style socket protection to apply to probe instances, and
// auto_detect_interface interface binding handles desktop routing.
func newProtectorPlatform(bridge.SocketProtector) (adapter.PlatformInterface, error) {
	return nil, nil
}
