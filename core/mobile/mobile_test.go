package mobile

import (
	"encoding/json"
	"strings"
	"testing"
)

func decodeEnvelope(t *testing.T, raw string) envelope {
	t.Helper()
	var env envelope
	if err := json.Unmarshal([]byte(raw), &env); err != nil {
		t.Fatalf("bad envelope %q: %v", raw, err)
	}
	return env
}

func TestMobileParseAndBuild(t *testing.T) {
	env := decodeEnvelope(t, ParseImportJSON(
		"trojan://pw@tr.example:443?sni=tr.example#Trojan"))
	if !env.OK {
		t.Fatalf("parse failed: %+v", env.Error)
	}
	settings := `{"mode":"autopilot","nodes":[
		{"name":"S","protocol":"socks","server":"127.0.0.1","port":1080},
		{"name":"H","protocol":"http","server":"127.0.0.1","port":8080}]}`
	env = decodeEnvelope(t, BuildConfigJSON(settings))
	if !env.OK {
		t.Fatalf("build failed: %+v", env.Error)
	}
	data, _ := json.Marshal(env.Data)
	if !strings.Contains(string(data), `"active_tag":"auto"`) {
		t.Fatalf("build data: %s", data)
	}
}

func TestMobileStartWithoutEngine(t *testing.T) {
	settings := `{"mode":"manual","nodes":[
		{"name":"S","protocol":"socks","server":"127.0.0.1","port":1080}]}`
	version := decodeEnvelope(t, Version())
	versionData, _ := json.Marshal(version.Data)
	engineReady := strings.Contains(string(versionData), `"engine_ready":true`)
	env := decodeEnvelope(t, Start(settings))
	if engineReady {
		// Tagged build: the real engine attempts the start (TUN creation
		// normally fails unprivileged in tests); either outcome must be
		// structured, and a successful start is stopped again.
		if env.OK {
			Stop()
		} else if env.Error == nil || env.Error.Code == "" {
			t.Fatalf("start envelope: %+v", env)
		}
	} else if env.OK || env.Error == nil || env.Error.Code != "engine_unavailable" {
		t.Fatalf("start envelope: %+v", env)
	}
	env = decodeEnvelope(t, StatusJSON())
	if !env.OK {
		t.Fatalf("status: %+v", env)
	}
	env = decodeEnvelope(t, StatsJSON())
	if !env.OK {
		t.Fatalf("stats: %+v", env)
	}
	env = decodeEnvelope(t, ParseImportJSON("not a config"))
	if env.OK || env.Error.Code == "" {
		t.Fatalf("garbage parse should fail structured: %+v", env)
	}
}

type fakeProtector struct{ lastFd int64 }

func (f *fakeProtector) Protect(fd int64) bool { f.lastFd = fd; return true }

func TestMobileVersionTunAndProtector(t *testing.T) {
	env := decodeEnvelope(t, Version())
	if !env.OK {
		t.Fatalf("version: %+v", env)
	}
	data, _ := json.Marshal(env.Data)
	if !strings.Contains(string(data), `"version":"0.2.0"`) {
		t.Fatalf("version data: %s", data)
	}
	// StartTun with a bogus fd is a structured error, never a crash or
	// fake success: engine_unavailable without sing-box linked, a real
	// start failure (bad fd) with it.
	settings := `{"mode":"manual","platform":"android","nodes":[` +
		`{"name":"S","protocol":"socks","server":"127.0.0.1","port":1080}]}`
	env = decodeEnvelope(t, StartTun(1<<20, settings))
	if env.OK || env.Error == nil || env.Error.Code == "" {
		t.Fatalf("startTun envelope: %+v", env)
	}
	if !strings.Contains(string(data), `"engine_ready":true`) &&
		env.Error.Code != "engine_unavailable" {
		t.Fatalf("startTun without engine: %+v", env.Error)
	}
	env = decodeEnvelope(t, StartTun(-1, settings))
	if env.OK || env.Error == nil || env.Error.Code != "invalid_tun_fd" {
		t.Fatalf("startTun bad fd envelope: %+v", env)
	}
	if env := decodeEnvelope(t, SetSocketProtector(&fakeProtector{})); !env.OK {
		t.Fatalf("set protector: %+v", env)
	}
	if env := decodeEnvelope(t, ClearSocketProtector()); !env.OK {
		t.Fatalf("clear protector: %+v", env)
	}
	if env := decodeEnvelope(t, SetSocketProtector(nil)); !env.OK {
		t.Fatalf("set nil protector: %+v", env)
	}
	// Stats honestly report unavailable until an engine session runs.
	env = decodeEnvelope(t, StatsJSON())
	data, _ = json.Marshal(env.Data)
	if !env.OK || !strings.Contains(string(data), `"available":false`) {
		t.Fatalf("stats envelope: %s", data)
	}
	_ = Stop()
}

// TestMobileProbeStubNodeKind: the app's probe payload shape (stub +
// raw URI) must produce classified results, not a bare failure.
func TestMobileProbeStubNodeKind(t *testing.T) {
	payload := `{"mode":"tcp","nodes":[{"id":"1","name":"WS","protocol":"vless",` +
		`"server":"127.0.0.1","port":1,` +
		`"raw":"vless://11111111-2222-3333-4444-555555555555@127.0.0.1:1?type=ws&security=tls#WS"}]}`
	env := decodeEnvelope(t, ProbeJSON(payload))
	if !env.OK {
		t.Fatalf("probe envelope: %+v", env.Error)
	}
	data, _ := json.Marshal(env.Data)
	if !strings.Contains(string(data), `"error_kind":"refused"`) {
		t.Fatalf("probe data missing classified kind: %s", data)
	}
	// StartTun with tun-disabled settings is a structured error.
	env = decodeEnvelope(t, StartTun(42,
		`{"mode":"manual","tun":{"enabled":false},"nodes":[{"name":"S","protocol":"socks","server":"127.0.0.1","port":1080}]}`))
	if env.OK || env.Error == nil || env.Error.Code != "tun_disabled" {
		t.Fatalf("startTun tun-disabled envelope: %+v", env)
	}
}
