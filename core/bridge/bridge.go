// Package bridge is the JSON-RPC-ish core API used by the Flutter app via
// FFI (desktop) and gomobile (mobile). Config building and probing work
// without a linked sing-box engine; Start/SwitchNode return a structured
// engine_unavailable error until the engine adapter is linked
// (build tags: with_singbox with_quic with_wireguard with_utls).
package bridge

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/Mrzinex/UniGate/core/configbuilder"
	"github.com/Mrzinex/UniGate/core/parser"
	"github.com/Mrzinex/UniGate/core/probe"
)

// Version is the UniGate core version reported to the app.
const Version = "0.2.0"

// Error is a structured bridge error with a machine-readable code.
type Error struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

func (e *Error) Error() string { return e.Code + ": " + e.Message }

func errf(code, format string, args ...any) *Error {
	return &Error{Code: code, Message: fmt.Sprintf(format, args...)}
}

// ErrEngineUnavailable is returned by Start/SwitchNode without sing-box.
var ErrEngineUnavailable = &Error{
	Code: "engine_unavailable",
	Message: "sing-box engine is not linked in this build; rebuild with tags " +
		"'with_singbox with_quic with_wireguard with_utls'. " +
		"Config building, parsing and TCP probing still work.",
}

// Engine is the runtime that actually carries traffic. Implemented by
// engine/singbox behind the with_singbox build tag.
type Engine interface {
	Start(ctx context.Context, configJSON []byte) error
	Stop() error
	SwitchNode(tag string) error
}

// TunEngine is an Engine that can run on a caller-supplied TUN file
// descriptor (Android VpnService). The engine duplicates the fd, so the
// caller may close its own copy once StartTun returns.
type TunEngine interface {
	StartTun(ctx context.Context, fd int, configJSON []byte) error
}

// TrafficSource is an Engine that reports real counted traffic totals for
// the current engine instance (uplink = bytes sent by local apps into the
// tunnel, downlink = bytes delivered back). ok is false when no instance
// is running. Totals restart from zero for each new instance; the bridge
// folds deltas into session counters, so restarts never lose or
// double-count bytes.
type TrafficSource interface {
	TrafficTotals() (uplink, downlink int64, ok bool)
}

// SocketProtector marks an outbound socket fd as bypassing the VPN
// (Android VpnService.protect). Returning false aborts that dial.
type SocketProtector func(fd int) bool

// protectorEngine is implemented by engines that accept a SocketProtector.
type protectorEngine interface {
	SetSocketProtector(protector SocketProtector)
}

type unavailableEngine struct{}

func (unavailableEngine) Start(context.Context, []byte) error { return ErrEngineUnavailable }
func (unavailableEngine) Stop() error                         { return nil }
func (unavailableEngine) SwitchNode(string) error             { return ErrEngineUnavailable }

// Status describes the bridge/engine state.
type Status struct {
	Running     bool                    `json:"running"`
	EngineReady bool                    `json:"engine_ready"`
	ActiveTag   string                  `json:"active_tag,omitempty"`
	FinalTag    string                  `json:"final_tag,omitempty"`
	StartedAt   string                  `json:"started_at,omitempty"`
	UptimeSec   int64                   `json:"uptime_sec,omitempty"`
	Warnings    []configbuilder.Warning `json:"warnings,omitempty"`
}

// Stats is a traffic snapshot: cumulative session bytes plus current
// rates. Available is false when no traffic-counting engine has run in
// this session (e.g. the default build without sing-box linked); the
// counters are then honestly zero rather than fabricated.
type Stats struct {
	UplinkBytes   int64   `json:"uplink_bytes"`
	DownlinkBytes int64   `json:"downlink_bytes"`
	UplinkBps     float64 `json:"uplink_bps"`
	DownlinkBps   float64 `json:"downlink_bps"`
	Available     bool    `json:"available"`
}

type statsSample struct {
	at       time.Time
	uplink   int64
	downlink int64
}

// Bridge owns engine state and traffic counters. Safe for concurrent use.
type Bridge struct {
	mu        sync.Mutex
	engine    Engine
	running   bool
	activeTag string
	finalTag  string
	startedAt time.Time
	warnings  []configbuilder.Warning
	config    []byte
	settings  *configbuilder.Settings

	uplink   atomic.Int64
	downlink atomic.Int64

	statsMu    sync.Mutex
	lastSample statsSample
	// Folded engine traffic: session totals accumulate deltas of the
	// engine instance totals (lastEngine* is the last folded reading).
	sessionUp    int64
	sessionDown  int64
	lastEngineUp int64
	lastEngineDn int64
	statsSeen    bool
	now          func() time.Time

	protector SocketProtector
	tunActive bool
}

// New creates a Bridge. A nil engine means "not linked" (structured errors
// from Start/SwitchNode, everything else works).
func New(engine Engine) *Bridge {
	if engine == nil {
		engine = unavailableEngine{}
	}
	return &Bridge{engine: engine, now: time.Now}
}

// SetEngine swaps the engine (used by desktop/mobile entrypoints that link
// sing-box conditionally). Not safe to call while running.
func (b *Bridge) SetEngine(engine Engine) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if engine == nil {
		engine = unavailableEngine{}
	}
	b.engine = engine
	if pe, ok := engine.(protectorEngine); ok && b.protector != nil {
		pe.SetSocketProtector(b.protector)
	}
}

// SetSocketProtector registers the platform socket protector (Android
// VpnService.protect) with the engine. Call before Start/StartTun; pass
// nil to clear. Without a protector the app must exclude its own package
// from the VPN (split-tunnel exclude_packages) or outbound sockets loop
// back into the tunnel.
func (b *Bridge) SetSocketProtector(protector SocketProtector) {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.protector = protector
	if pe, ok := b.engine.(protectorEngine); ok {
		pe.SetSocketProtector(protector)
	}
}

func (b *Bridge) engineReady() bool {
	_, unavailable := b.engine.(unavailableEngine)
	return !unavailable
}

// startOptions selects how the engine instance is launched.
type startOptions struct {
	useTun bool
	tunFd  int
}

// Start accepts either a configbuilder.Settings JSON document or a raw
// sing-box config JSON (detected by the presence of "outbounds").
func (b *Bridge) Start(ctx context.Context, payload []byte) error {
	return b.startPayload(ctx, payload, startOptions{})
}

// StartTun is Start on a caller-supplied TUN fd (Android VpnService).
// The config must contain a tun inbound; the engine duplicates fd, so the
// caller may close its copy after StartTun returns. Reload is not
// supported after StartTun (the fd belongs to the VPN session): Stop and
// call StartTun again with a fresh fd instead.
func (b *Bridge) StartTun(ctx context.Context, fd int, payload []byte) error {
	if fd < 0 {
		return errf("invalid_tun_fd", "tun fd must be >= 0, got %d", fd)
	}
	return b.startPayload(ctx, payload, startOptions{useTun: true, tunFd: fd})
}

func (b *Bridge) startPayload(ctx context.Context, payload []byte, opts startOptions) error {
	var probeObj map[string]json.RawMessage
	if err := json.Unmarshal(payload, &probeObj); err != nil {
		return errf("invalid_payload", "payload is not JSON: %v", err)
	}
	if _, isConfig := probeObj["outbounds"]; isConfig {
		return b.startWithConfig(ctx, payload, opts)
	}
	var settings configbuilder.Settings
	if err := json.Unmarshal(payload, &settings); err != nil {
		return errf("invalid_settings", "cannot decode settings: %v", err)
	}
	return b.startWithSettings(ctx, settings, opts)
}

// StartWithSettings builds the config, then starts the engine.
func (b *Bridge) StartWithSettings(ctx context.Context, settings configbuilder.Settings) error {
	return b.startWithSettings(ctx, settings, startOptions{})
}

func (b *Bridge) startWithSettings(ctx context.Context, settings configbuilder.Settings, opts startOptions) error {
	res, err := configbuilder.Build(settings)
	if err != nil {
		return err
	}
	b.mu.Lock()
	b.settings = &settings
	b.activeTag = res.ActiveTag
	b.finalTag = res.FinalTag
	b.warnings = res.Warnings
	b.mu.Unlock()
	return b.startConfig(ctx, res.Config, opts)
}

// StartWithConfig starts the engine with a raw sing-box config.
func (b *Bridge) StartWithConfig(ctx context.Context, configJSON []byte) error {
	return b.startWithConfig(ctx, configJSON, startOptions{})
}

func (b *Bridge) startWithConfig(ctx context.Context, configJSON []byte, opts startOptions) error {
	if err := configbuilder.Validate(configJSON); err != nil {
		return err
	}
	b.mu.Lock()
	b.settings = nil
	b.warnings = nil
	b.mu.Unlock()
	return b.startConfig(ctx, configJSON, opts)
}

func (b *Bridge) startConfig(ctx context.Context, configJSON []byte, opts startOptions) error {
	b.mu.Lock()
	if b.running {
		b.mu.Unlock()
		return errf("already_running", "engine is already running; Stop or Reload first")
	}
	engine := b.engine
	b.mu.Unlock()

	var err error
	if opts.useTun {
		tunEngine, ok := engine.(TunEngine)
		if !ok {
			if !b.engineReady() {
				return ErrEngineUnavailable
			}
			return errf("tun_unsupported", "linked engine does not accept a TUN fd on this platform")
		}
		err = tunEngine.StartTun(ctx, opts.tunFd, configJSON)
	} else {
		err = engine.Start(ctx, configJSON)
	}
	if err != nil {
		return err
	}
	b.mu.Lock()
	b.running = true
	b.tunActive = opts.useTun
	b.config = append([]byte(nil), configJSON...)
	b.startedAt = b.now()
	b.mu.Unlock()
	b.ResetStats()
	return nil
}

// Stop stops the engine. Stopping a stopped bridge is a no-op. Final
// traffic totals are folded into the session counters first, so Stats
// keeps reporting the finished session after Stop.
func (b *Bridge) Stop() error {
	b.mu.Lock()
	if !b.running {
		b.mu.Unlock()
		return nil
	}
	engine := b.engine
	b.mu.Unlock()
	b.foldEngineTraffic(engine)
	if err := engine.Stop(); err != nil {
		return err
	}
	b.mu.Lock()
	b.running = false
	b.tunActive = false
	b.mu.Unlock()
	return nil
}

// SwitchNode switches the selector to the given node tag (manual mode).
func (b *Bridge) SwitchNode(tag string) error {
	b.mu.Lock()
	running, engine := b.running, b.engine
	b.mu.Unlock()
	if !running {
		if !b.engineReady() {
			return ErrEngineUnavailable
		}
		return errf("not_running", "engine is not running")
	}
	return engine.SwitchNode(tag)
}

// Reload rebuilds from the last settings (or restarts with the last raw
// config) — used after routing/WARP/gaming changes.
func (b *Bridge) Reload(ctx context.Context) error {
	b.mu.Lock()
	settings, config, tunActive := b.settings, b.config, b.tunActive
	b.mu.Unlock()
	if tunActive {
		return errf("tun_reload_unsupported",
			"cannot Reload a TUN session; Stop and StartTun again with a fresh fd")
	}
	if err := b.Stop(); err != nil {
		return err
	}
	switch {
	case settings != nil:
		return b.StartWithSettings(ctx, *settings)
	case config != nil:
		return b.StartWithConfig(ctx, config)
	default:
		return errf("nothing_to_reload", "no previous start payload")
	}
}

// Status returns the current state snapshot.
func (b *Bridge) Status() Status {
	b.mu.Lock()
	defer b.mu.Unlock()
	st := Status{
		Running:     b.running,
		EngineReady: b.engineReady(),
		ActiveTag:   b.activeTag,
		FinalTag:    b.finalTag,
		Warnings:    b.warnings,
	}
	if b.running {
		st.StartedAt = b.startedAt.Format(time.RFC3339)
		st.UptimeSec = int64(b.now().Sub(b.startedAt).Seconds())
	}
	return st
}

// Probe modes.
const (
	ProbeTCP    = "tcp"
	ProbeGaming = "gaming"
	ProbeReal   = "real"
)

// ProbeResult unifies probe outcomes for JSON transport.
type ProbeResult struct {
	Mode      string            `json:"mode"`
	Results   []probe.Result    `json:"results,omitempty"`
	Stability []probe.Stability `json:"stability,omitempty"`
}

// Probe runs tcp|gaming|real probing over nodes.
func (b *Bridge) Probe(ctx context.Context, mode string, nodes []parser.Node) (ProbeResult, error) {
	switch strings.ToLower(mode) {
	case "", ProbeTCP:
		return ProbeResult{
			Mode:    ProbeTCP,
			Results: probe.PingNodes(ctx, nodes, 5*time.Second, 16),
		}, nil
	case ProbeGaming:
		out := ProbeResult{Mode: ProbeGaming}
		for _, node := range nodes {
			out.Stability = append(out.Stability,
				probe.GamingProbe(ctx, node, 20, 100*time.Millisecond, 2*time.Second))
		}
		out.Stability = probe.RankGaming(out.Stability)
		return out, nil
	case ProbeReal:
		var delayer probe.RealDelayer
		b.mu.Lock()
		if d, ok := b.engine.(probe.RealDelayer); ok {
			delayer = d
		}
		b.mu.Unlock()
		out := ProbeResult{Mode: ProbeReal}
		for _, node := range nodes {
			ms, err := probe.RealDelay(ctx, delayer, node, "")
			r := probe.Result{
				Name: node.Name, Server: node.Server, Port: node.Port,
				Protocol: string(node.Protocol), DelayMs: float64(ms),
			}
			if err != nil {
				r.DelayMs = -1
				r.Error = err.Error()
			}
			out.Results = append(out.Results, r)
		}
		if delayer == nil {
			return out, probe.ErrRealDelayUnavailable
		}
		return out, nil
	default:
		return ProbeResult{}, errf("invalid_probe_mode", "mode must be tcp, gaming or real")
	}
}

// AddTraffic records bytes carried outside the engine's own counting
// (e.g. a platform TUN shim). Counters are atomic and lock-free; engine
// traffic from TrafficSource is folded in separately by Stats.
func (b *Bridge) AddTraffic(uplinkDelta, downlinkDelta int64) {
	if uplinkDelta > 0 {
		b.uplink.Add(uplinkDelta)
	}
	if downlinkDelta > 0 {
		b.downlink.Add(downlinkDelta)
	}
}

// foldEngineTrafficLocked accumulates the delta between the engine's
// current instance totals and the last folded reading into the session
// counters. A reading lower than the last one means the engine instance
// restarted (totals reset to zero), so the whole reading is the delta.
// Caller must hold statsMu.
func (b *Bridge) foldEngineTrafficLocked(engine Engine) {
	source, ok := engine.(TrafficSource)
	if !ok {
		return
	}
	up, down, running := source.TrafficTotals()
	if !running {
		return
	}
	b.sessionUp += counterDelta(b.lastEngineUp, up)
	b.sessionDown += counterDelta(b.lastEngineDn, down)
	b.lastEngineUp = up
	b.lastEngineDn = down
	b.statsSeen = true
}

func (b *Bridge) foldEngineTraffic(engine Engine) {
	b.statsMu.Lock()
	defer b.statsMu.Unlock()
	b.foldEngineTrafficLocked(engine)
}

// counterDelta is the bytes counted between two cumulative readings,
// treating a decrease as a counter reset (new engine instance).
func counterDelta(prev, current int64) int64 {
	if current < prev {
		return current
	}
	return current - prev
}

// ResetStats zeroes the session counters and the rate sample. It runs on
// every successful Start/StartTun, so Stats always describes the current
// session. The engine baseline is re-read so bytes counted before the
// reset are not folded back in.
func (b *Bridge) ResetStats() {
	b.uplink.Store(0)
	b.downlink.Store(0)
	b.mu.Lock()
	engine := b.engine
	b.mu.Unlock()
	b.statsMu.Lock()
	b.sessionUp = 0
	b.sessionDown = 0
	b.lastEngineUp = 0
	b.lastEngineDn = 0
	b.statsSeen = false
	if source, ok := engine.(TrafficSource); ok {
		if up, down, running := source.TrafficTotals(); running {
			b.lastEngineUp = up
			b.lastEngineDn = down
			b.statsSeen = true
		}
	}
	b.lastSample = statsSample{at: b.now()}
	b.statsMu.Unlock()
}

// Stats returns cumulative session counters and rates computed from the
// previous Stats call's sample (first call after reset reports 0 bps).
// Poll at a steady interval (e.g. 1s) for meaningful rates.
func (b *Bridge) Stats() Stats {
	b.mu.Lock()
	engine := b.engine
	b.mu.Unlock()
	now := b.now()
	b.statsMu.Lock()
	b.foldEngineTrafficLocked(engine)
	up := b.sessionUp + b.uplink.Load()
	down := b.sessionDown + b.downlink.Load()
	available := b.statsSeen
	prev := b.lastSample
	b.lastSample = statsSample{at: now, uplink: up, downlink: down}
	b.statsMu.Unlock()
	return Stats{
		UplinkBytes:   up,
		DownlinkBytes: down,
		UplinkBps:     rateBps(prev.uplink, up, prev.at, now),
		DownlinkBps:   rateBps(prev.downlink, down, prev.at, now),
		Available:     available,
	}
}

// rateBps is the pure rate math: bytes/sec between two samples.
func rateBps(prevBytes, bytes int64, prevAt, at time.Time) float64 {
	elapsed := at.Sub(prevAt).Seconds()
	if elapsed <= 0 || prevAt.IsZero() {
		return 0
	}
	delta := bytes - prevBytes
	if delta < 0 {
		delta = 0 // counter reset
	}
	return float64(delta) / elapsed
}
