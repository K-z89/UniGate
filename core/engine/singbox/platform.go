//go:build with_singbox && (android || linux)

package singbox

import (
	"context"
	"fmt"
	"net/netip"
	"sync"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/option"
	tun "github.com/sagernet/sing-tun"
	"github.com/sagernet/sing/common/control"
	"github.com/sagernet/sing/common/logger"
	"github.com/sagernet/sing/common/x/list"
	"golang.org/x/sys/unix"

	"github.com/Mrzinex/UniGate/core/bridge"
)

// tunPlatform is the minimal adapter.PlatformInterface for running on a
// caller-supplied TUN fd (Android VpnService). Routes, addresses, MTU and
// per-app rules are configured by the app on VpnService.Builder before
// establish(); sing-box only reads/writes packets on the fd. Outbound
// sockets are kept out of the tunnel via the SocketProtector callback
// (VpnService.protect) when one is registered; otherwise the app must
// exclude its own package from the VPN.
type tunPlatform struct {
	fd        int
	protector bridge.SocketProtector
	addresses []netip.Addr
}

var _ adapter.PlatformInterface = (*tunPlatform)(nil)

func newTunPlatform(fd int, protector bridge.SocketProtector) (adapter.PlatformInterface, error) {
	if fd < 0 {
		return nil, fmt.Errorf("tun fd must be >= 0, got %d", fd)
	}
	return &tunPlatform{fd: fd, protector: protector}, nil
}

// newProtectorPlatform returns a platform interface that only carries
// the socket protector (no TUN fd), for ephemeral real-delay probe
// instances: their outbound sockets must bypass a running VPN exactly
// like the main instance's do. Nil protector, nil platform.
func newProtectorPlatform(protector bridge.SocketProtector) (adapter.PlatformInterface, error) {
	if protector == nil {
		return nil, nil
	}
	return &tunPlatform{fd: -1, protector: protector}, nil
}

func (p *tunPlatform) Initialize(adapter.NetworkManager) error { return nil }

func (p *tunPlatform) UsePlatformAutoDetectInterfaceControl() bool {
	return p.protector != nil
}

func (p *tunPlatform) AutoDetectInterfaceControl(fd int) error {
	if p.protector == nil {
		return nil
	}
	if !p.protector(fd) {
		return fmt.Errorf("socket protect failed for fd %d", fd)
	}
	return nil
}

// UsePlatformInterface is only true when a real TUN fd was supplied;
// a protector-only platform (probing) must not claim the TUN inbound.
func (p *tunPlatform) UsePlatformInterface() bool { return p.fd >= 0 }

// OpenInterface duplicates the caller's fd (the caller keeps ownership of
// its copy) and hands the duplicate to sing-tun, which skips all
// address/route configuration for externally-owned fds.
func (p *tunPlatform) OpenInterface(options *tun.Options, _ option.TunPlatformOptions) (tun.Tun, error) {
	if p.fd < 0 {
		return nil, fmt.Errorf("no tun fd supplied to platform interface")
	}
	dupFd, err := unix.Dup(p.fd)
	if err != nil {
		return nil, fmt.Errorf("duplicating tun fd: %w", err)
	}
	options.FileDescriptor = dupFd
	options.AutoRoute = false
	options.StrictRoute = false
	p.addresses = p.addresses[:0]
	for _, prefix := range options.Inet4Address {
		p.addresses = append(p.addresses, prefix.Addr())
	}
	for _, prefix := range options.Inet6Address {
		p.addresses = append(p.addresses, prefix.Addr())
	}
	iface, err := tun.New(*options)
	if err != nil {
		unix.Close(dupFd)
		return nil, fmt.Errorf("opening tun from fd: %w", err)
	}
	return iface, nil
}

func (p *tunPlatform) ProcessPlatformOptions(option.TunPlatformOptions) error {
	return nil
}

// UsePlatformDefaultInterfaceMonitor must be true whenever
// auto_detect_interface is on (normalizeTunConfig forces it when a
// protector is registered, because sing-box only applies the platform
// protect control to outbound dials under it). Without a platform
// monitor sing-box creates its own netlink network monitor and, with
// auto_detect_interface enforcing it, treats creation failure as
// fatal at box.New. Android bans NETLINK_ROUTE sockets for app uids
// (sing-tun returns ErrNetlinkBanned: "netlink socket in Android is
// banned by Google"), so every Android connect failed before the TUN
// inbound even opened, while Windows (native monitor) worked. That
// was the v0.1.1 "Android does not connect at all" regression.
func (p *tunPlatform) UsePlatformDefaultInterfaceMonitor() bool { return true }

func (p *tunPlatform) CreateDefaultInterfaceMonitor(logger.Logger) tun.DefaultInterfaceMonitor {
	return &platformInterfaceMonitor{}
}

// platformInterfaceMonitor is a no-op tun.DefaultInterfaceMonitor: it
// exists so sing-box skips its netlink monitor on Android (see above)
// while still applying the protector control. It never reports a
// default interface and never fires callbacks, so sing-box does not
// reset connections on network changes; Android itself reroutes the
// protected outbound sockets. Feeding real interface updates from
// ConnectivityManager via a gomobile callback is a future upgrade,
// not a connect prerequisite. Start/Close must return nil: the
// network manager treats a monitor Start error as fatal.
type platformInterfaceMonitor struct {
	mu           sync.Mutex
	callbacks    list.List[tun.DefaultInterfaceUpdateCallback]
	myInterfaces []string
}

var _ tun.DefaultInterfaceMonitor = (*platformInterfaceMonitor)(nil)

func (m *platformInterfaceMonitor) Start() error { return nil }

func (m *platformInterfaceMonitor) Close() error { return nil }

func (m *platformInterfaceMonitor) DefaultInterface() *control.Interface {
	return nil
}

func (m *platformInterfaceMonitor) OverrideAndroidVPN() bool { return false }

func (m *platformInterfaceMonitor) AndroidVPNEnabled() bool { return false }

func (m *platformInterfaceMonitor) RegisterCallback(
	callback tun.DefaultInterfaceUpdateCallback,
) *list.Element[tun.DefaultInterfaceUpdateCallback] {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.callbacks.PushBack(callback)
}

func (m *platformInterfaceMonitor) UnregisterCallback(
	element *list.Element[tun.DefaultInterfaceUpdateCallback],
) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.callbacks.Remove(element)
}

func (m *platformInterfaceMonitor) RegisterMyInterface(interfaceName string) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.myInterfaces = append(m.myInterfaces, interfaceName)
}

func (m *platformInterfaceMonitor) MyInterfaces() []string {
	m.mu.Lock()
	defer m.mu.Unlock()
	return append([]string(nil), m.myInterfaces...)
}

func (p *tunPlatform) UsePlatformNetworkInterfaces() bool { return false }

func (p *tunPlatform) NetworkInterfaces() ([]adapter.NetworkInterface, error) {
	return nil, nil
}

func (p *tunPlatform) UnderNetworkExtension() bool { return false }

func (p *tunPlatform) UnderAppStore() bool { return false }

func (p *tunPlatform) NetworkExtensionIncludeAllNetworks() bool { return false }

func (p *tunPlatform) ClearDNSCache() {}

func (p *tunPlatform) RequestPermissionForWIFIState() error { return nil }

func (p *tunPlatform) UsePlatformWIFIMonitor() bool { return false }

func (p *tunPlatform) ReadWIFIState(context.Context) adapter.WIFIState {
	return adapter.WIFIState{}
}

func (p *tunPlatform) UsePlatformConnectionOwnerFinder() bool { return false }

func (p *tunPlatform) FindConnectionOwner(*adapter.FindConnectionOwnerRequest) (*adapter.ConnectionOwner, error) {
	return nil, fmt.Errorf("connection owner lookup not supported")
}

func (p *tunPlatform) UsePlatformNotification() bool { return false }

func (p *tunPlatform) SendNotification(*adapter.Notification) error { return nil }

func (p *tunPlatform) CancelNotification(string, int32) error { return nil }

func (p *tunPlatform) MyInterfaceAddress() []netip.Addr { return p.addresses }

func (p *tunPlatform) UsePlatformNeighborResolver() bool { return false }

func (p *tunPlatform) StartNeighborMonitor(adapter.NeighborUpdateListener) error {
	return fmt.Errorf("neighbor monitor not supported")
}

func (p *tunPlatform) CloseNeighborMonitor(adapter.NeighborUpdateListener) error {
	return nil
}

func (p *tunPlatform) UsePlatformShell() bool { return false }

func (p *tunPlatform) CheckPlatformShell() error {
	return fmt.Errorf("platform shell not supported")
}

func (p *tunPlatform) OpenShellSession(*adapter.PlatformUser, string, []string, string, int32, int32) (adapter.ShellSession, error) {
	return nil, fmt.Errorf("platform shell not supported")
}

func (p *tunPlatform) LookupUser(string) (*adapter.PlatformUser, error) {
	return nil, fmt.Errorf("user lookup not supported")
}

func (p *tunPlatform) LookupSFTPServer() (string, error) {
	return "", fmt.Errorf("sftp not supported")
}

func (p *tunPlatform) ReadSystemSSHHostKey() ([]byte, error) {
	return nil, fmt.Errorf("ssh host key not supported")
}

func (p *tunPlatform) TailscaleHostname() string { return "" }

func (p *tunPlatform) UsePlatformBridge() bool { return false }

func (p *tunPlatform) CreateBridge(adapter.BridgeOptions) (adapter.BridgeSession, error) {
	return nil, fmt.Errorf("platform bridge not supported")
}
