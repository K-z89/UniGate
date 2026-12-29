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

// Stats is a traffic snapshot: cumulative bytes plus current rates.
type Stats struct {
	UplinkBytes   int64   `json:"uplink_bytes"`
	DownlinkBytes int64   `json:"downlink_bytes"`
	UplinkBps     float64 `json:"uplink_bps"`
	DownlinkBps   float64 `json:"downlink_bps"`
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
	now        func() time.Time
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
}

func (b *Bridge) engineReady() bool {
	_, unavailable := b.engine.(unavailableEngine)
	return !unavailable
}

// Start accepts either a configbuilder.Settings JSON document or a raw
// sing-box config JSON (detected by the presence of "outbounds").
func (b *Bridge) Start(ctx context.Context, payload []byte) error {
	var probeObj map[string]json.RawMessage
	if err := json.Unmarshal(payload, &probeObj); err != nil {
		return errf("invalid_payload", "payload is not JSON: %v", err)
	}
	if _, isConfig := probeObj["outbounds"]; isConfig {
		return b.StartWithConfig(ctx, payload)
	}
	var settings configbuilder.Settings
	if err := json.Unmarshal(payload, &settings); err != nil {
		return errf("invalid_settings", "cannot decode settings: %v", err)
	}
	return b.StartWithSettings(ctx, settings)
}

// StartWithSettings builds the config, then starts the engine.
func (b *Bridge) StartWithSettings(ctx context.Context, settings configbuilder.Settings) error {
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
	return b.startConfig(ctx, res.Config)
}

// StartWithConfig starts the engine with a raw sing-box config.
func (b *Bridge) StartWithConfig(ctx context.Context, configJSON []byte) error {
	if err := configbuilder.Validate(configJSON); err != nil {
		return err
	}
	b.mu.Lock()
	b.settings = nil
	b.warnings = nil
	b.mu.Unlock()
	return b.startConfig(ctx, configJSON)
}

func (b *Bridge) startConfig(ctx context.Context, configJSON []byte) error {
	b.mu.Lock()
	if b.running {
		b.mu.Unlock()
		return errf("already_running", "engine is already running; Stop or Reload first")
	}
	engine := b.engine
	b.mu.Unlock()

	if err := engine.Start(ctx, configJSON); err != nil {
		return err
	}
	b.mu.Lock()
	b.running = true
	b.config = append([]byte(nil), configJSON...)
	b.startedAt = b.now()
	b.mu.Unlock()
	b.ResetStats()
	return nil
}

// Stop stops the engine. Stopping a stopped bridge is a no-op.
func (b *Bridge) Stop() error {
	b.mu.Lock()
	if !b.running {
		b.mu.Unlock()
		return nil
	}
	engine := b.engine
	b.mu.Unlock()
	if err := engine.Stop(); err != nil {
		return err
	}
	b.mu.Lock()
	b.running = false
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
	settings, config := b.settings, b.config
	b.mu.Unlock()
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

// AddTraffic records bytes carried by the engine. The sing-box adapter (or a
// platform TUN shim) feeds this; counters are atomic and lock-free.
func (b *Bridge) AddTraffic(uplinkDelta, downlinkDelta int64) {
	if uplinkDelta > 0 {
		b.uplink.Add(uplinkDelta)
	}
	if downlinkDelta > 0 {
		b.downlink.Add(downlinkDelta)
	}
}

// ResetStats zeroes counters and the rate sample.
func (b *Bridge) ResetStats() {
	b.uplink.Store(0)
	b.downlink.Store(0)
	b.statsMu.Lock()
	b.lastSample = statsSample{at: b.now()}
	b.statsMu.Unlock()
}

// Stats returns cumulative counters and rates computed from the previous
// Stats call's sample (first call after reset reports 0 bps).
func (b *Bridge) Stats() Stats {
	up, down := b.uplink.Load(), b.downlink.Load()
	now := b.now()
	b.statsMu.Lock()
	prev := b.lastSample
	b.lastSample = statsSample{at: now, uplink: up, downlink: down}
	b.statsMu.Unlock()
	return Stats{
		UplinkBytes:   up,
		DownlinkBytes: down,
		UplinkBps:     rateBps(prev.uplink, up, prev.at, now),
		DownlinkBps:   rateBps(prev.downlink, down, prev.at, now),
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
