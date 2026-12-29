package bridge

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/Mrzinex/UniGate/core/configbuilder"
	"github.com/Mrzinex/UniGate/core/parser"
	"github.com/Mrzinex/UniGate/core/probe"
)

func TestStatsRateMath(t *testing.T) {
	base := time.Unix(1000, 0)
	if got := rateBps(0, 1000, base, base.Add(2*time.Second)); got != 500 {
		t.Fatalf("rate = %f, want 500", got)
	}
	if got := rateBps(1000, 1000, base, base.Add(time.Second)); got != 0 {
		t.Fatalf("idle rate = %f", got)
	}
	if got := rateBps(1000, 10, base, base.Add(time.Second)); got != 0 {
		t.Fatalf("reset rate = %f", got)
	}
	if got := rateBps(0, 1000, time.Time{}, base); got != 0 {
		t.Fatalf("zero-sample rate = %f", got)
	}
}

func TestBridgeStatsWithFakeClock(t *testing.T) {
	b := New(nil)
	now := time.Unix(2000, 0)
	b.now = func() time.Time { return now }
	b.ResetStats()
	b.AddTraffic(2000, 6000)
	now = now.Add(2 * time.Second)
	stats := b.Stats()
	if stats.UplinkBytes != 2000 || stats.DownlinkBytes != 6000 ||
		stats.UplinkBps != 1000 || stats.DownlinkBps != 3000 {
		t.Fatalf("stats: %+v", stats)
	}
	now = now.Add(time.Second)
	stats = b.Stats()
	if stats.UplinkBps != 0 || stats.DownlinkBps != 0 {
		t.Fatalf("idle stats: %+v", stats)
	}
}

type fakeEngine struct {
	started  bool
	switched string
	config   []byte
}

func (f *fakeEngine) Start(_ context.Context, config []byte) error {
	f.started = true
	f.config = config
	return nil
}
func (f *fakeEngine) Stop() error { f.started = false; return nil }
func (f *fakeEngine) SwitchNode(tag string) error {
	f.switched = tag
	return nil
}

func testSettings() configbuilder.Settings {
	return configbuilder.Settings{
		Mode: configbuilder.ModeManual,
		Nodes: []parser.Node{{
			Name: "Socks", Protocol: parser.ProtoSOCKS, Server: "127.0.0.1", Port: 1080,
		}},
	}
}

func TestBridgeLifecycleWithFakeEngine(t *testing.T) {
	engine := &fakeEngine{}
	b := New(engine)
	if err := b.StartWithSettings(context.Background(), testSettings()); err != nil {
		t.Fatal(err)
	}
	st := b.Status()
	if !st.Running || !st.EngineReady || st.ActiveTag != "proxy" {
		t.Fatalf("status: %+v", st)
	}
	if err := b.StartWithSettings(context.Background(), testSettings()); err == nil {
		t.Fatal("double start should fail")
	}
	if err := b.SwitchNode("Socks"); err != nil || engine.switched != "Socks" {
		t.Fatalf("switch: err=%v switched=%q", err, engine.switched)
	}
	if err := b.Reload(context.Background()); err != nil {
		t.Fatal(err)
	}
	if !b.Status().Running {
		t.Fatal("should be running after reload")
	}
	if err := b.Stop(); err != nil || b.Status().Running {
		t.Fatalf("stop: err=%v", err)
	}
	if err := b.Stop(); err != nil {
		t.Fatal("double stop should be a no-op")
	}
}

func TestBridgeWithoutEngine(t *testing.T) {
	b := New(nil)
	err := b.StartWithSettings(context.Background(), testSettings())
	var berr *Error
	if !errors.As(err, &berr) || berr.Code != "engine_unavailable" {
		t.Fatalf("start without engine: %v", err)
	}
	if b.Status().EngineReady {
		t.Fatal("engine should report not ready")
	}
	// Probing still works (TCP against closed port returns -1, no error),
	// real delay reports unavailable honestly.
	nodes := []parser.Node{{Name: "x", Protocol: parser.ProtoSOCKS, Server: "127.0.0.1", Port: 1}}
	res, err := b.Probe(context.Background(), ProbeTCP, nodes)
	if err != nil || len(res.Results) != 1 || res.Results[0].DelayMs != -1 {
		t.Fatalf("tcp probe: %+v err=%v", res, err)
	}
	_, err = b.Probe(context.Background(), ProbeReal, nodes)
	var perr *probe.Error
	if !errors.As(err, &perr) || perr.Code != "real_delay_unavailable" {
		t.Fatalf("real probe: %v", err)
	}
}

func TestBridgeStartAutoDetect(t *testing.T) {
	engine := &fakeEngine{}
	b := New(engine)
	settingsJSON := []byte(`{"mode":"manual","nodes":[{"name":"S","protocol":"socks","server":"127.0.0.1","port":1080}]}`)
	if err := b.Start(context.Background(), settingsJSON); err != nil {
		t.Fatal(err)
	}
	if err := b.Stop(); err != nil {
		t.Fatal(err)
	}
	configJSON := []byte(`{"outbounds":[{"type":"direct","tag":"direct"}],
		"route":{"final":"direct"},
		"dns":{"servers":[{"type":"local","tag":"dns-local"}],"final":"dns-local"}}`)
	if err := b.Start(context.Background(), configJSON); err != nil {
		t.Fatal(err)
	}
}
