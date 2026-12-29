//go:build with_singbox

package singbox

import (
	"context"
	"encoding/json"
	"fmt"
	"sync"
	"time"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/trafficcontrol"
	"github.com/sagernet/sing-box/common/urltest"
	"github.com/sagernet/sing-box/include"
	"github.com/sagernet/sing-box/option"
	"github.com/sagernet/sing/service"

	"github.com/Mrzinex/UniGate/core/bridge"
	"github.com/Mrzinex/UniGate/core/configbuilder"
	"github.com/Mrzinex/UniGate/core/parser"
)

func init() { Available = true }

// Engine is a bridge.Engine backed by a real sing-box instance. It also
// implements probe.RealDelayer via ephemeral single-outbound instances,
// bridge.TrafficSource via sing-box's trafficcontrol manager, and
// bridge.TunEngine on Android/Linux (caller-supplied TUN fd).
type Engine struct {
	mu        sync.Mutex
	instance  *box.Box
	traffic   *trafficcontrol.Manager
	protector bridge.SocketProtector
}

var (
	_ bridge.Engine        = (*Engine)(nil)
	_ bridge.TunEngine     = (*Engine)(nil)
	_ bridge.TrafficSource = (*Engine)(nil)
)

// SetSocketProtector registers the platform socket protector used to keep
// outbound sockets out of the VPN tunnel (Android VpnService.protect).
// Call before Start/StartTun; nil clears it.
func (e *Engine) SetSocketProtector(protector bridge.SocketProtector) {
	e.mu.Lock()
	defer e.mu.Unlock()
	e.protector = protector
}

// TrafficTotals returns real counted bytes for the running instance:
// uplink is bytes read from local apps (upload), downlink is bytes
// written back to them, as counted by sing-box's connection tracker on
// every routed TCP connection, UDP packet connection and TUN flow.
// ok is false when no instance is running.
func (e *Engine) TrafficTotals() (uplink, downlink int64, ok bool) {
	e.mu.Lock()
	traffic := e.traffic
	e.mu.Unlock()
	if traffic == nil {
		return 0, 0, false
	}
	uplink, downlink = traffic.Total()
	return uplink, downlink, true
}

// New creates a sing-box engine.
func New() *Engine { return &Engine{} }

// ValidateConfig parses configJSON with sing-box's own option parser
// (strict: unknown fields rejected), without starting anything.
func ValidateConfig(configJSON []byte) error {
	_, err := parseOptions(configJSON)
	return err
}

func parseOptions(configJSON []byte) (option.Options, error) {
	ctx := include.Context(context.Background())
	var options option.Options
	if err := options.UnmarshalJSONContext(ctx, configJSON); err != nil {
		return option.Options{}, fmt.Errorf("sing-box config invalid: %w", err)
	}
	return options, nil
}

func newInstance(configJSON []byte) (*box.Box, error) {
	return newInstanceWithPlatform(configJSON, nil)
}

func newInstanceWithPlatform(configJSON []byte, platform adapter.PlatformInterface) (*box.Box, error) {
	options, err := parseOptions(configJSON)
	if err != nil {
		return nil, err
	}
	ctx := include.Context(context.Background())
	if platform != nil {
		ctx = service.ContextWith[adapter.PlatformInterface](ctx, platform)
	}
	instance, err := box.New(box.Options{
		Options: options,
		Context: ctx,
	})
	if err != nil {
		return nil, fmt.Errorf("creating sing-box instance: %w", err)
	}
	return instance, nil
}

// Start creates and starts a sing-box instance from configJSON. A TUN
// inbound in the config is opened by sing-box itself (desktop); on
// Android use StartTun with the VpnService fd instead.
func (e *Engine) Start(_ context.Context, configJSON []byte) error {
	return e.start(configJSON, nil)
}

// StartTun starts sing-box on a caller-supplied TUN fd (Android
// VpnService.establish()). The config must contain a tun inbound; its
// address/MTU/stack settings are used, while routes and per-app rules
// are whatever the app configured on the VpnService.Builder (sing-box
// cannot change them). The fd is duplicated, so the caller may close
// its copy after StartTun returns. Supported on Android and Linux.
func (e *Engine) StartTun(_ context.Context, fd int, configJSON []byte) error {
	e.mu.Lock()
	protector := e.protector
	e.mu.Unlock()
	platform, err := newTunPlatform(fd, protector)
	if err != nil {
		return err
	}
	if protector != nil {
		// The protector is invoked through sing-box's
		// auto-detect-interface dial control; make sure it is on
		// regardless of what the config builder emitted.
		configJSON, err = withAutoDetectInterface(configJSON)
		if err != nil {
			return err
		}
	}
	return e.start(configJSON, platform)
}

func (e *Engine) start(configJSON []byte, platform adapter.PlatformInterface) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.instance != nil {
		return fmt.Errorf("sing-box engine already running")
	}
	instance, err := newInstanceWithPlatform(configJSON, platform)
	if err != nil {
		return err
	}
	// Count real traffic: the router wraps every routed connection,
	// packet connection and TUN flow with this tracker. The manager's
	// lifecycle Start only wires event subscribers, which we do not use;
	// Total() works without it and events are dropped non-blockingly.
	traffic := trafficcontrol.NewManager()
	instance.Router().AppendTracker(traffic)
	if err := instance.Start(); err != nil {
		instance.Close()
		return fmt.Errorf("starting sing-box: %w", err)
	}
	e.instance = instance
	e.traffic = traffic
	return nil
}

// Stop closes the running instance.
func (e *Engine) Stop() error {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.instance == nil {
		return nil
	}
	err := e.instance.Close()
	e.instance = nil
	e.traffic = nil
	return err
}

// SwitchNode selects a node in the "proxy" selector outbound.
func (e *Engine) SwitchNode(tag string) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.instance == nil {
		return fmt.Errorf("sing-box engine is not running")
	}
	outbound, ok := e.instance.Outbound().Outbound("proxy")
	if !ok {
		return fmt.Errorf("no selector outbound %q (autopilot/gaming mode?)", "proxy")
	}
	selector, ok := outbound.(interface{ SelectOutbound(string) bool })
	if !ok {
		return fmt.Errorf("outbound %q is not a selector", "proxy")
	}
	if !selector.SelectOutbound(tag) {
		return fmt.Errorf("node tag %q not found in selector", tag)
	}
	return nil
}

// RealDelay spins up an ephemeral sing-box instance containing only the
// given node outbound and URLTests through it. The instance is always
// closed before returning.
func (e *Engine) RealDelay(ctx context.Context, node parser.Node, url string) (int64, error) {
	configJSON, tag, err := ephemeralConfig(node)
	if err != nil {
		return -1, err
	}
	instance, err := newInstance(configJSON)
	if err != nil {
		return -1, err
	}
	defer instance.Close()
	if err := instance.Start(); err != nil {
		return -1, fmt.Errorf("starting ephemeral sing-box: %w", err)
	}
	outbound, ok := instance.Outbound().Outbound(tag)
	if !ok {
		// WireGuard nodes are endpoints, not outbounds.
		if endpoint, found := instance.Endpoint().Get(tag); found {
			outbound = endpoint
			ok = true
		}
	}
	if !ok {
		return -1, fmt.Errorf("ephemeral outbound %q not found", tag)
	}
	probeCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	delay, err := urltest.URLTest(probeCtx, url, outbound)
	if err != nil {
		return -1, err
	}
	return int64(delay), nil
}

// ephemeralConfig builds a minimal sing-box config with a single node.
func ephemeralConfig(node parser.Node) ([]byte, string, error) {
	const tag = "probe-out"
	obj, isEndpoint, _, err := configbuilder.NodeOutbound(node, tag, false)
	if err != nil {
		return nil, "", err
	}
	config := map[string]any{
		"log":   map[string]any{"level": "error", "timestamp": false},
		"route": map[string]any{"final": tag},
		"dns": map[string]any{
			"servers": []any{map[string]any{"type": "local", "tag": "dns-local"}},
			"final":   "dns-local",
		},
	}
	if isEndpoint {
		config["endpoints"] = []any{obj}
		config["outbounds"] = []any{map[string]any{"type": "direct", "tag": "direct"}}
	} else {
		config["outbounds"] = []any{obj, map[string]any{"type": "direct", "tag": "direct"}}
	}
	raw, err := json.Marshal(config)
	return raw, tag, err
}

// withAutoDetectInterface returns configJSON with
// route.auto_detect_interface forced to true.
func withAutoDetectInterface(configJSON []byte) ([]byte, error) {
	var config map[string]any
	if err := json.Unmarshal(configJSON, &config); err != nil {
		return nil, fmt.Errorf("parsing config for tun start: %w", err)
	}
	route, _ := config["route"].(map[string]any)
	if route == nil {
		route = map[string]any{}
		config["route"] = route
	}
	route["auto_detect_interface"] = true
	return json.Marshal(config)
}
