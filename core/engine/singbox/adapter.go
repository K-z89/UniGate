//go:build with_singbox

package singbox

import (
	"context"
	"encoding/json"
	"fmt"
	"path/filepath"
	"strings"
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
	configJSON, err = normalizeTunConfig(configJSON, protector != nil)
	if err != nil {
		return err
	}
	return e.start(configJSON, platform)
}

func (e *Engine) start(configJSON []byte, platform adapter.PlatformInterface) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.instance != nil {
		return fmt.Errorf("sing-box engine already running")
	}
	err := e.startOnce(configJSON, platform)
	if err != nil && strings.Contains(err.Error(), "initial rule-set") {
		// A remote rule-set's initial download is fatal at sing-box
		// start, and it is fetched through the proxy before the TUN
		// carries anything. If that fetch fails (node down, rule-set
		// host filtered, first run with no cache) the whole VPN used
		// to stay down behind an established TUN. Retry once without
		// the remote rule-sets: routing degrades to the remaining
		// rules (typically global proxy) instead of no traffic at
		// all. The next successful start with a warm cache or a
		// reachable rule-set host restores full routing.
		if stripped, changed, stripErr := stripRemoteRuleSets(configJSON); stripErr == nil && changed {
			if retryErr := e.startOnce(stripped, platform); retryErr == nil {
				return nil
			} else {
				return retryErr
			}
		}
	}
	return err
}

// startOnce creates and starts one instance. Caller holds e.mu and has
// checked no instance is running.
func (e *Engine) startOnce(configJSON []byte, platform adapter.PlatformInterface) error {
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
	node = node.Hydrated()
	e.mu.Lock()
	protector := e.protector
	e.mu.Unlock()
	platform, _ := newProtectorPlatform(protector)
	configJSON, tag, err := ephemeralConfig(node, platform != nil)
	if err != nil {
		return -1, err
	}
	instance, err := newInstanceWithPlatform(configJSON, platform)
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
	probeCtx, cancel := context.WithTimeout(ctx, 12*time.Second)
	defer cancel()
	delay, err := urltest.URLTest(probeCtx, url, outbound)
	if err != nil {
		return -1, err
	}
	return int64(delay), nil
}

// ephemeralConfig builds a minimal sing-box config with a single node.
//
// The DNS section matters as much as the outbound: the node's hostname
// is resolved through route.default_domain_resolver before dialing, and
// sing-box's type=local resolver is dead on Android (no
// /etc/resolv.conf, falls back to 127.0.0.1:53), which made every
// real-delay probe to a hostname node time out. Use the same explicit
// UDP bootstrap resolver as the main config builder, detoured direct
// (and socket-protected when a protector platform is present, so the
// probe does not route into a running TUN).
func ephemeralConfig(node parser.Node, useProtector bool) ([]byte, string, error) {
	const tag = "probe-out"
	obj, isEndpoint, _, err := configbuilder.NodeOutbound(node, tag, false)
	if err != nil {
		return nil, "", err
	}
	route := map[string]any{
		"final":                   tag,
		"default_domain_resolver": "dns-local",
	}
	if useProtector {
		route["auto_detect_interface"] = true
	}
	config := map[string]any{
		"log":   map[string]any{"level": "error", "timestamp": false},
		"route": route,
		"dns": map[string]any{
			// No detour: direct system dialer (detour: "direct" is
			// rejected by sing-box for empty direct outbounds).
			"servers": []any{map[string]any{
				"type": "udp", "tag": "dns-local",
				"server": configbuilder.DefaultDNSBootstrapServer,
			}},
			"final":    "dns-local",
			"strategy": "prefer_ipv4",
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

// normalizeTunConfig rewrites a config for a caller-supplied TUN fd
// (Android VpnService) so platform assumptions the config builder may
// not have known about cannot silently blackhole traffic:
//
//   - a tun inbound must exist (otherwise StartTun would "succeed"
//     with nothing reading the fd);
//   - route.auto_detect_interface is forced on when a socket
//     protector is registered, because sing-box only applies the
//     platform protect control to outbound dials under it;
//   - type=local DNS servers become the explicit UDP bootstrap
//     resolver (type=local is dead on Android, see ephemeralConfig);
//   - cache_file without an absolute path is dropped: the default
//     cache.db in the process cwd is unwritable on Android and a
//     cache_file open failure is fatal at start. The Android service
//     injects an absolute private-storage path when it wants the
//     rule-set cache;
//   - TUN MTU is capped at 1500 to match the VpnService.Builder MTU
//     cap, and dns_mode defaults to hijack so the TUN DNS hijack
//     addresses the service advertises actually intercept.
func normalizeTunConfig(configJSON []byte, useProtector bool) ([]byte, error) {
	var config map[string]any
	if err := json.Unmarshal(configJSON, &config); err != nil {
		return nil, fmt.Errorf("parsing config for tun start: %w", err)
	}
	route, _ := config["route"].(map[string]any)
	if route == nil {
		route = map[string]any{}
		config["route"] = route
	}
	if useProtector {
		route["auto_detect_interface"] = true
	}
	if dns, ok := config["dns"].(map[string]any); ok {
		if servers, ok := dns["servers"].([]any); ok {
			for _, item := range servers {
				server, ok := item.(map[string]any)
				if !ok {
					continue
				}
				// sing-box rejects detour to an empty direct outbound;
				// no detour already means the direct system dialer.
				if server["detour"] == "direct" {
					delete(server, "detour")
				}
				if server["type"] != "local" {
					continue
				}
				server["type"] = "udp"
				server["server"] = configbuilder.DefaultDNSBootstrapServer
				delete(server, "prefer_go")
				delete(server, "neighbor_domain")
			}
		}
	}
	if experimental, ok := config["experimental"].(map[string]any); ok {
		if cacheFile, ok := experimental["cache_file"].(map[string]any); ok {
			path, _ := cacheFile["path"].(string)
			if path == "" || !filepath.IsAbs(path) {
				delete(experimental, "cache_file")
			}
		}
		if len(experimental) == 0 {
			delete(config, "experimental")
		}
	}
	hasTun := false
	if inbounds, ok := config["inbounds"].([]any); ok {
		for _, item := range inbounds {
			inbound, ok := item.(map[string]any)
			if !ok || inbound["type"] != "tun" {
				continue
			}
			hasTun = true
			if mtu, ok := inbound["mtu"].(float64); ok && mtu > 1500 {
				inbound["mtu"] = 1500
			}
			if _, hasMode := inbound["dns_mode"]; !hasMode {
				inbound["dns_mode"] = "hijack"
			}
		}
	}
	if !hasTun {
		return nil, fmt.Errorf("config has no tun inbound; StartTun requires one")
	}
	return json.Marshal(config)
}

// stripRemoteRuleSets removes remote rule-sets and every route/DNS
// rule referencing them. Used by the start fallback in Engine.start.
// changed is false when the config has no remote rule-sets.
func stripRemoteRuleSets(configJSON []byte) (out []byte, changed bool, err error) {
	var config map[string]any
	if err := json.Unmarshal(configJSON, &config); err != nil {
		return nil, false, err
	}
	route, _ := config["route"].(map[string]any)
	if route == nil {
		return configJSON, false, nil
	}
	removed := map[string]bool{}
	if sets, ok := route["rule_set"].([]any); ok {
		kept := sets[:0]
		for _, item := range sets {
			set, ok := item.(map[string]any)
			if ok && set["type"] == "remote" {
				if tag, _ := set["tag"].(string); tag != "" {
					removed[tag] = true
				}
				continue
			}
			kept = append(kept, item)
		}
		if len(kept) == 0 {
			delete(route, "rule_set")
		} else {
			route["rule_set"] = kept
		}
	}
	if len(removed) == 0 {
		return configJSON, false, nil
	}
	dropRules := func(rules []any) []any {
		kept := rules[:0]
		for _, item := range rules {
			rule, ok := item.(map[string]any)
			if ok {
				if refs, ok := rule["rule_set"].([]any); ok {
					hit := false
					for _, ref := range refs {
						if tag, _ := ref.(string); removed[tag] {
							hit = true
							break
						}
					}
					if hit {
						continue
					}
				}
			}
			kept = append(kept, item)
		}
		return kept
	}
	if rules, ok := route["rules"].([]any); ok {
		route["rules"] = dropRules(rules)
	}
	if dns, ok := config["dns"].(map[string]any); ok {
		if rules, ok := dns["rules"].([]any); ok {
			if kept := dropRules(rules); len(kept) == 0 {
				delete(dns, "rules")
			} else {
				dns["rules"] = kept
			}
		}
	}
	out, err = json.Marshal(config)
	return out, err == nil, err
}
