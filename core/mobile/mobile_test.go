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
	env := decodeEnvelope(t, Start(settings))
	if env.OK || env.Error == nil || env.Error.Code != "engine_unavailable" {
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
