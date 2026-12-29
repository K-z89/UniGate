// Package mobile is the gomobile-friendly API surface: exported functions
// use only string parameters/returns (JSON envelopes), so the package binds
// cleanly with `gomobile bind` for Android (.aar) and Apple (.xcframework).
//
// Every function returns a JSON envelope:
//
//	{"ok": true,  "data": {...}}
//	{"ok": false, "error": {"code": "...", "message": "..."}}
package mobile

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"github.com/Mrzinex/UniGate/core/bridge"
	"github.com/Mrzinex/UniGate/core/configbuilder"
	"github.com/Mrzinex/UniGate/core/parser"
	"github.com/Mrzinex/UniGate/core/warp"
)

var core = bridge.New(nil)

type envelope struct {
	OK    bool       `json:"ok"`
	Data  any        `json:"data,omitempty"`
	Error *errorBody `json:"error,omitempty"`
}

type errorBody struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

func ok(data any) string {
	raw, _ := json.Marshal(envelope{OK: true, Data: data})
	return string(raw)
}

func fail(err error) string {
	body := &errorBody{Code: "internal_error", Message: err.Error()}
	// Extract structured codes from our packages without importing cycles.
	var coded interface{ GetCode() string }
	_ = coded
	switch e := err.(type) {
	case *parser.Error:
		body = &errorBody{Code: e.Code, Message: e.Message}
	case *configbuilder.Error:
		body = &errorBody{Code: e.Code, Message: e.Message}
	case *bridge.Error:
		body = &errorBody{Code: e.Code, Message: e.Message}
	case *warp.Error:
		body = &errorBody{Code: e.Code, Message: e.Message}
	default:
		// probe.Error and friends: "code: message" prefix convention.
		if msg := err.Error(); len(msg) > 0 {
			for i, c := range msg {
				if c == ':' && i > 0 {
					code := msg[:i]
					valid := true
					for _, r := range code {
						if !(r >= 'a' && r <= 'z' || r == '_') {
							valid = false
							break
						}
					}
					if valid {
						body = &errorBody{Code: code, Message: msg[i+2:]}
					}
					break
				}
			}
		}
	}
	raw, _ := json.Marshal(envelope{OK: false, Error: body})
	return string(raw)
}

var errEmpty = errors.New("empty_input: input is empty")

// Start starts the engine from a settings JSON or raw sing-box config JSON.
func Start(payloadJSON string) string {
	if payloadJSON == "" {
		return fail(errEmpty)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	if err := core.Start(ctx, []byte(payloadJSON)); err != nil {
		return fail(err)
	}
	return ok(core.Status())
}

// Version returns the core version and whether the sing-box engine is
// linked into this build.
func Version() string {
	status := core.Status()
	return ok(map[string]any{
		"version":      bridge.Version,
		"engine_ready": status.EngineReady,
	})
}

// SocketProtector is implemented by the Android app (VpnService.protect)
// so outbound sockets bypass the VPN tunnel. gomobile binds it as the
// Java interface com.unigate.mobile.SocketProtector with method
// boolean protect(long fd).
type SocketProtector interface {
	Protect(fd int64) bool
}

// SetSocketProtector registers the platform socket protector. Call before
// StartTun. Without it, the app must exclude its own package from the
// VPN or outbound traffic loops back into the tunnel.
func SetSocketProtector(protector SocketProtector) string {
	if protector == nil {
		core.SetSocketProtector(nil)
		return ok(map[string]any{"protector": false})
	}
	core.SetSocketProtector(func(fd int) bool {
		return protector.Protect(int64(fd))
	})
	return ok(map[string]any{"protector": true})
}

// ClearSocketProtector removes the registered socket protector.
func ClearSocketProtector() string {
	core.SetSocketProtector(nil)
	return ok(map[string]any{"protector": false})
}

// StartTun starts the engine on a caller-supplied TUN fd (Android
// VpnService). payloadJSON is settings JSON or a raw sing-box config
// containing a tun inbound, exactly like Start. The core duplicates fd;
// the caller may close its copy after StartTun returns.
func StartTun(fd int64, payloadJSON string) string {
	if payloadJSON == "" {
		return fail(errEmpty)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	if err := core.StartTun(ctx, int(fd), []byte(payloadJSON)); err != nil {
		return fail(err)
	}
	return ok(core.Status())
}

// Stop stops the engine.
func Stop() string {
	if err := core.Stop(); err != nil {
		return fail(err)
	}
	return ok(core.Status())
}

// SwitchNode switches the active node by tag (manual mode).
func SwitchNode(tag string) string {
	if err := core.SwitchNode(tag); err != nil {
		return fail(err)
	}
	return ok(core.Status())
}

// Reload rebuilds and restarts with the last settings/config.
func Reload() string {
	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Second)
	defer cancel()
	if err := core.Reload(ctx); err != nil {
		return fail(err)
	}
	return ok(core.Status())
}

// StatusJSON returns the engine status envelope.
func StatusJSON() string { return ok(core.Status()) }

// StatsJSON returns cumulative traffic and current rates.
func StatsJSON() string { return ok(core.Stats()) }

// ProbeJSON probes nodes. Input: {"mode":"tcp|gaming|real","nodes":[...]}.
func ProbeJSON(payloadJSON string) string {
	var payload struct {
		Mode  string        `json:"mode"`
		Nodes []parser.Node `json:"nodes"`
	}
	if err := json.Unmarshal([]byte(payloadJSON), &payload); err != nil {
		return fail(&bridge.Error{Code: "invalid_payload", Message: "cannot decode probe payload"})
	}
	ctx, cancel := context.WithTimeout(context.Background(), 120*time.Second)
	defer cancel()
	res, err := core.Probe(ctx, payload.Mode, payload.Nodes)
	if err != nil {
		return fail(err)
	}
	return ok(res)
}

// ParseImportJSON auto-detects and parses any import text. Subscription
// URLs are fetched over the network; everything else parses offline.
func ParseImportJSON(raw string) string {
	if raw == "" {
		return fail(errEmpty)
	}
	res, err := parser.Parse(raw)
	if err != nil {
		return fail(err)
	}
	if res.Kind == parser.KindSubscriptionURL {
		ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
		defer cancel()
		res, err = parser.FetchSubscription(ctx, res.Subscription.URL, nil)
		if err != nil {
			return fail(err)
		}
	}
	return ok(res)
}

// BuildConfigJSON compiles settings JSON into a sing-box config envelope
// ({config, warnings, active_tag, final_tag, node_tags}).
func BuildConfigJSON(settingsJSON string) string {
	var settings configbuilder.Settings
	if err := json.Unmarshal([]byte(settingsJSON), &settings); err != nil {
		return fail(&bridge.Error{Code: "invalid_settings", Message: "cannot decode settings JSON"})
	}
	res, err := configbuilder.Build(settings)
	if err != nil {
		return fail(err)
	}
	return ok(res)
}

// RegisterWarpJSON registers a free WARP account and persists it to
// accountPath (0600). Returns the account JSON (contains secrets; the app
// must store it in its private storage and never log it).
func RegisterWarpJSON(accountPath string) string {
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	client := &warp.Client{}
	account, err := client.Register(ctx)
	if err != nil {
		return fail(err)
	}
	if accountPath != "" {
		if err := warp.Save(account, accountPath); err != nil {
			return fail(err)
		}
	}
	return ok(account)
}

// ImportWarpLicenseJSON applies a WARP+ license key to the saved account.
func ImportWarpLicenseJSON(accountPath string, licenseKey string) string {
	account, err := warp.Load(accountPath)
	if err != nil {
		return fail(err)
	}
	ctx, cancel := context.WithTimeout(context.Background(), 45*time.Second)
	defer cancel()
	if err := (&warp.Client{}).ApplyLicense(ctx, account, licenseKey); err != nil {
		return fail(err)
	}
	if err := warp.Save(account, accountPath); err != nil {
		return fail(err)
	}
	return ok(account)
}
