//go:build with_singbox

package singbox

import (
	"context"
	"encoding/json"
	"fmt"
	"sync"
	"time"

	box "github.com/sagernet/sing-box"
	"github.com/sagernet/sing-box/common/urltest"
	"github.com/sagernet/sing-box/include"
	"github.com/sagernet/sing-box/option"

	"github.com/Mrzinex/UniGate/core/configbuilder"
	"github.com/Mrzinex/UniGate/core/parser"
)

func init() { Available = true }

// Engine is a bridge.Engine backed by a real sing-box instance. It also
// implements probe.RealDelayer via ephemeral single-outbound instances.
type Engine struct {
	mu       sync.Mutex
	instance *box.Box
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
	options, err := parseOptions(configJSON)
	if err != nil {
		return nil, err
	}
	instance, err := box.New(box.Options{
		Options: options,
		Context: include.Context(context.Background()),
	})
	if err != nil {
		return nil, fmt.Errorf("creating sing-box instance: %w", err)
	}
	return instance, nil
}

// Start creates and starts a sing-box instance from configJSON.
func (e *Engine) Start(_ context.Context, configJSON []byte) error {
	e.mu.Lock()
	defer e.mu.Unlock()
	if e.instance != nil {
		return fmt.Errorf("sing-box engine already running")
	}
	instance, err := newInstance(configJSON)
	if err != nil {
		return err
	}
	if err := instance.Start(); err != nil {
		instance.Close()
		return fmt.Errorf("starting sing-box: %w", err)
	}
	e.instance = instance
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
