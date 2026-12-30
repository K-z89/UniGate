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
	// startMu serialises Start/StartTun/Stop. mu only guards the
	// fields below and is never held across instance.Start: that call
	// can block tens of seconds on a remote rule-set download, and
	// holding mu across it froze TrafficTotals, SetSocketProtector
	// (queued ahead of buildConfig on Android) and SwitchNode for
	// the whole connect.
	startMu   sync.Mutex
	mu        sync.Mutex
	instance  *box.Box
	traffic   *trafficcontrol.Manager
	protector bridge.SocketProtector
	degraded  bool
	// abandoned is closed when a start goroutine that outlived its
	// deadline finally returns; new starts refuse until then.
	abandoned chan struct{}
}

// Start deadlines. The caller's context (60s from the mobile entry)
// is honoured; these only cap sub-attempts. A first attempt carrying
// remote rule-sets gets ruleSetStartTimeout: their initial download
// is fatal-or-blocking at sing-box start and fetched through the
// proxy, so a blackholing node used to hang connect forever (the
// context was previously ignored entirely). On timeout/error the
// start retries once without remote rule-sets (degraded routing)
// inside the remaining budget instead of leaving no VPN at all.
var (
	ruleSetStartTimeout = 25 * time.Second
	defaultStartTimeout = 50 * time.Second
	startCloseGrace     = 10 * time.Second
)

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
func (e *Engine) Start(ctx context.Context, configJSON []byte) error {
	return e.start(ctx, configJSON, nil)
}

// StartTun starts sing-box on a caller-supplied TUN fd (Android
// VpnService.establish()). The config must contain a tun inbound; its
// address/MTU/stack settings are used, while routes and per-app rules
// are whatever the app configured on the VpnService.Builder (sing-box
// cannot change them). The fd is duplicated, so the caller may close
// its copy after StartTun returns. Supported on Android and Linux.
func (e *Engine) StartTun(ctx context.Context, fd int, configJSON []byte) error {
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
	return e.start(ctx, configJSON, platform)
}

// LastStartDegraded reports whether the running instance started
// without its remote rule-sets (initial download failed or timed
// out). Surfaced in bridge Status for connect diagnostics.
func (e *Engine) LastStartDegraded() bool {
	e.mu.Lock()
	defer e.mu.Unlock()
	return e.degraded
}

func (e *Engine) start(ctx context.Context, configJSON []byte, platform adapter.PlatformInterface) error {
	e.startMu.Lock()
	defer e.startMu.Unlock()
	e.mu.Lock()
	running := e.instance != nil
	abandoned := e.abandoned
	e.degraded = false
	e.mu.Unlock()
	if running {
		return fmt.Errorf("already_running: sing-box engine already running")
	}
	if abandoned != nil {
		select {
		case <-abandoned:
			e.mu.Lock()
			e.abandoned = nil
			e.mu.Unlock()
		default:
			return fmt.Errorf("core_start_timeout: previous sing-box start is still shutting down; retry in a few seconds")
		}
	}
	if _, hasDeadline := ctx.Deadline(); !hasDeadline {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(ctx, defaultStartTimeout)
		defer cancel()
	}

	attemptCtx := ctx
	if hasRemoteRuleSets(configJSON) {
		var cancel context.CancelFunc
		attemptCtx, cancel = context.WithTimeout(ctx, ruleSetStartTimeout)
		defer cancel()
	}
	err := e.startOnce(attemptCtx, configJSON, platform)
	if err == nil {
		return nil
	}
	// A remote rule-set's initial download is fatal at sing-box
	// start, and it is fetched through the proxy before the TUN
	// carries anything. If that fetch fails or hangs (node down,
	// rule-set host filtered, first run with no cache) the whole
	// VPN used to stay down behind an established TUN. Retry once
	// without the remote rule-sets: routing degrades to the
	// remaining rules (typically global proxy) instead of no
	// traffic at all. The next successful start with a warm cache
	// or a reachable rule-set host restores full routing.
	if strings.Contains(err.Error(), "initial rule-set") ||
		strings.Contains(err.Error(), "core_start_timeout") {
		if stripped, changed, stripErr := stripRemoteRuleSets(configJSON); stripErr == nil && changed {
			if ctx.Err() != nil {
				return err
			}
			e.mu.Lock()
			e.degraded = true
			e.mu.Unlock()
			if retryErr := e.startOnce(ctx, stripped, platform); retryErr == nil {
				return nil
			} else {
				e.mu.Lock()
				e.degraded = false
				e.mu.Unlock()
				return retryErr
			}
		}
	}
	return err
}

// hasRemoteRuleSets reports whether the config carries remote
// rule-sets whose initial download can block instance start.
func hasRemoteRuleSets(configJSON []byte) bool {
	var config map[string]any
	if err := json.Unmarshal(configJSON, &config); err != nil {
		return false
	}
	route, _ := config["route"].(map[string]any)
	sets, _ := route["rule_set"].([]any)
	for _, item := range sets {
		if set, ok := item.(map[string]any); ok && set["type"] == "remote" {
			return true
		}
	}
	return false
}

// startOnce creates and starts one instance, bounded by ctx.
// Caller holds startMu and has checked no instance is running.
// instance.Start runs in a goroutine because sing-box gives it no
// context: on deadline the instance is closed (scope cancellation
// aborts the rule-set fetch) and given startCloseGrace to unwind.
// A start that still has not returned is abandoned: the caller gets
// a structured timeout and later starts refuse until it unwinds,
// so no path hangs silently.
func (e *Engine) startOnce(ctx context.Context, configJSON []byte, platform adapter.PlatformInterface) error {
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
	done := make(chan error, 1)
	go func() { done <- instance.Start() }()
	select {
	case err := <-done:
		if err != nil {
			instance.Close()
			return fmt.Errorf("starting sing-box: %w", err)
		}
	case <-ctx.Done():
		closed := make(chan struct{})
		go func() {
			instance.Close()
			close(closed)
		}()
		select {
		case <-done:
			// Start unwound (or even succeeded) after the deadline.
			// Wait (bounded) for Close too, so a degraded retry
			// does not race the old instance's listeners/TUN.
			select {
			case <-closed:
			case <-time.After(startCloseGrace):
			}
		case <-time.After(startCloseGrace):
			e.mu.Lock()
			e.abandoned = done2chan(done)
			e.mu.Unlock()
		}
		return fmt.Errorf("core_start_timeout: sing-box start did not finish before its deadline (%v); "+
			"a remote rule-set download through the proxy is the usual cause", ctx.Err())
	}
	e.mu.Lock()
	e.instance = instance
	e.traffic = traffic
	e.mu.Unlock()
	return nil
}

// done2chan adapts the start result channel to a plain done signal
// for the abandoned-start guard.
func done2chan(done chan error) chan struct{} {
	out := make(chan struct{})
	go func() {
		<-done
		close(out)
	}()
	return out
}

// Stop closes the running instance.
func (e *Engine) Stop() error {
	e.startMu.Lock()
	defer e.startMu.Unlock()
	e.mu.Lock()
	instance := e.instance
	abandoned := e.abandoned
	e.instance = nil
	e.traffic = nil
	e.degraded = false
	e.mu.Unlock()
	if instance == nil {
		if abandoned != nil {
			// Bounded wait for a timed-out start to unwind; never
			// block disconnect indefinitely on it.
			select {
			case <-abandoned:
				e.mu.Lock()
				e.abandoned = nil
				e.mu.Unlock()
			case <-time.After(startCloseGrace):
			}
		}
		return nil
	}
	return instance.Close()
}

// SwitchNode selects a node in the "proxy" selector outbound.
func (e *Engine) SwitchNode(tag string) error {
	e.mu.Lock()
	instance := e.instance
	e.mu.Unlock()
	if instance == nil {
		return fmt.Errorf("sing-box engine is not running")
	}
	outbound, ok := instance.Outbound().Outbound("proxy")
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
		// The platform supplies a no-op interface monitor (see
		// platform.go), so this does not make sing-box create its
		// netlink monitor, which Android bans for app uids and
		// which was fatal at instance creation in v0.1.1.
		route["auto_detect_interface"] = true
	} else {
		// Without a protector there is nothing for
		// auto_detect_interface to apply on Android, and leaving a
		// config-supplied true in place reintroduces the fatal
		// netlink monitor. The app excludes its own package from
		// the VPN in this mode.
		delete(route, "auto_detect_interface")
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
		// The platform supplies a no-op interface monitor (see
		// platform.go), so this does not make sing-box create its
		// netlink monitor, which Android bans for app uids and
		// which was fatal at instance creation in v0.1.1.
		route["auto_detect_interface"] = true
	} else {
		// Without a protector there is nothing for
		// auto_detect_interface to apply on Android, and leaving a
		// config-supplied true in place reintroduces the fatal
		// netlink monitor. The app excludes its own package from
		// the VPN in this mode.
		delete(route, "auto_detect_interface")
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
