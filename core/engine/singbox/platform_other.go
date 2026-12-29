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
