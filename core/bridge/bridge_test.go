package bridge

import (
	"context"
	"errors"
	"strings"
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

// fakeTrafficEngine is a fakeEngine that also reports traffic totals and
// accepts TUN starts, mimicking the sing-box adapter.
type fakeTrafficEngine struct {
	fakeEngine
	up, down  int64
	running   bool
	tunFd     int
	protector SocketProtector
}

func (f *fakeTrafficEngine) Start(ctx context.Context, config []byte) error {
	f.running = true
	f.up, f.down = 0, 0
	return f.fakeEngine.Start(ctx, config)
}

func (f *fakeTrafficEngine) StartTun(ctx context.Context, fd int, config []byte) error {
	f.tunFd = fd
	return f.Start(ctx, config)
}

func (f *fakeTrafficEngine) Stop() error {
	f.running = false
	return f.fakeEngine.Stop()
}

func (f *fakeTrafficEngine) TrafficTotals() (int64, int64, bool) {
	return f.up, f.down, f.running
}

func (f *fakeTrafficEngine) SetSocketProtector(p SocketProtector) { f.protector = p }

func TestBridgeStatsFoldsEngineTraffic(t *testing.T) {
	engine := &fakeTrafficEngine{}
	b := New(engine)
	now := time.Unix(3000, 0)
	b.now = func() time.Time { return now }

	if stats := b.Stats(); stats.Available || stats.UplinkBytes != 0 {
		t.Fatalf("pre-start stats: %+v", stats)
	}
	if err := b.StartWithSettings(context.Background(), testSettings()); err != nil {
		t.Fatal(err)
	}
	engine.up, engine.down = 1000, 4000
	now = now.Add(2 * time.Second)
	stats := b.Stats()
	if !stats.Available || stats.UplinkBytes != 1000 || stats.DownlinkBytes != 4000 ||
		stats.UplinkBps != 500 || stats.DownlinkBps != 2000 {
		t.Fatalf("stats after traffic: %+v", stats)
	}
	// More traffic folds as delta only.
	engine.up, engine.down = 1500, 4000
	now = now.Add(time.Second)
	stats = b.Stats()
	if stats.UplinkBytes != 1500 || stats.UplinkBps != 500 || stats.DownlinkBps != 0 {
		t.Fatalf("delta stats: %+v", stats)
	}
	// Stop folds final totals; session survives after stop.
	engine.up, engine.down = 2000, 9000
	if err := b.Stop(); err != nil {
		t.Fatal(err)
	}
	stats = b.Stats()
	if !stats.Available || stats.UplinkBytes != 2000 || stats.DownlinkBytes != 9000 {
		t.Fatalf("post-stop stats: %+v", stats)
	}
	// Restart resets the session (engine totals restart from zero).
	if err := b.StartWithSettings(context.Background(), testSettings()); err != nil {
		t.Fatal(err)
	}
	stats = b.Stats()
	if stats.UplinkBytes != 0 || stats.DownlinkBytes != 0 {
		t.Fatalf("stats not reset on start: %+v", stats)
	}
	engine.up, engine.down = 300, 700
	stats = b.Stats()
	if stats.UplinkBytes != 300 || stats.DownlinkBytes != 700 {
		t.Fatalf("new session stats: %+v", stats)
	}
	if err := b.Stop(); err != nil {
		t.Fatal(err)
	}
}

func TestCounterDelta(t *testing.T) {
	cases := []struct{ prev, current, want int64 }{
		{0, 0, 0}, {0, 100, 100}, {100, 100, 0}, {100, 250, 150},
		{100, 30, 30}, // engine restarted
	}
	for _, c := range cases {
		if got := counterDelta(c.prev, c.current); got != c.want {
			t.Fatalf("counterDelta(%d,%d)=%d want %d", c.prev, c.current, got, c.want)
		}
	}
}

func TestBridgeStartTunAndReloadGuard(t *testing.T) {
	engine := &fakeTrafficEngine{}
	b := New(engine)
	settingsJSON := []byte(`{"mode":"manual","platform":"android","nodes":[{"name":"S","protocol":"socks","server":"127.0.0.1","port":1080}]}`)
	if err := b.StartTun(context.Background(), -1, settingsJSON); err == nil {
		t.Fatal("negative fd should fail")
	}
	if err := b.StartTun(context.Background(), 42, settingsJSON); err != nil {
		t.Fatal(err)
	}
	if engine.tunFd != 42 || !b.Status().Running {
		t.Fatalf("tun start: fd=%d status=%+v", engine.tunFd, b.Status())
	}
	err := b.Reload(context.Background())
	var berr *Error
	if !errors.As(err, &berr) || berr.Code != "tun_reload_unsupported" {
		t.Fatalf("reload after tun: %v", err)
	}
	if !b.Status().Running {
		t.Fatal("failed reload must not stop the engine")
	}
	if err := b.Stop(); err != nil {
		t.Fatal(err)
	}
	// Plain fakeEngine has no TUN support.
	b2 := New(&fakeEngine{})
	err = b2.StartTun(context.Background(), 3, settingsJSON)
	if !errors.As(err, &berr) || berr.Code != "tun_unsupported" {
		t.Fatalf("tun unsupported: %v", err)
	}
	// No engine linked at all.
	b3 := New(nil)
	err = b3.StartTun(context.Background(), 3, settingsJSON)
	if !errors.As(err, &berr) || berr.Code != "engine_unavailable" {
		t.Fatalf("tun without engine: %v", err)
	}
}

func TestBridgeSocketProtectorForwarding(t *testing.T) {
	engine := &fakeTrafficEngine{}
	b := New(nil)
	called := false
	b.SetSocketProtector(func(fd int) bool { called = fd == 7; return true })
	// Protector registered before the engine is linked is applied on swap.
	b.SetEngine(engine)
	if engine.protector == nil || !engine.protector(7) || !called {
		t.Fatal("protector not forwarded to engine")
	}
	b.SetSocketProtector(nil)
	if engine.protector != nil {
		t.Fatal("protector not cleared")
	}
}

// fakeRealEngine records the nodes it was asked to real-delay probe.
type fakeRealEngine struct {
	fakeEngine
	probed []parser.Node
}

func (f *fakeRealEngine) RealDelay(_ context.Context, node parser.Node, _ string) (int64, error) {
	f.probed = append(f.probed, node)
	return 42, nil
}

// TestBridgeProbeHydratesStubNodes is the regression test for the
// all-nodes-timeout bug: the app sends stub nodes plus the raw URI,
// and the core must restore credentials before probing.
func TestBridgeProbeHydratesStubNodes(t *testing.T) {
	engine := &fakeRealEngine{}
	b := New(engine)
	raw := "vless://11111111-2222-3333-4444-555555555555@vip.example:443" +
		"?type=ws&security=tls&sni=vip.example&path=%2Fws&host=cdn.example#WS"
	stub := parser.Node{
		Name: "WS", Protocol: parser.ProtoVLESS,
		Server: "vip.example", Port: 443, Raw: raw,
	}
	res, err := b.Probe(context.Background(), ProbeReal, []parser.Node{stub})
	if err != nil {
		t.Fatal(err)
	}
	if len(res.Results) != 1 || res.Results[0].DelayMs != 42 {
		t.Fatalf("results: %+v", res.Results)
	}
	if len(engine.probed) != 1 || engine.probed[0].UUID == "" ||
		engine.probed[0].Transport == nil || engine.probed[0].TLS == nil {
		t.Fatalf("node not hydrated before real probe: %+v", engine.probed)
	}
}

// TestBridgeProbeTCPProtectorAndKind: TCP probe sockets go through the
// registered protector, and failures carry a classified error_kind.
func TestBridgeProbeTCPProtectorAndKind(t *testing.T) {
	b := New(nil)
	protected := 0
	b.SetSocketProtector(func(fd int) bool { protected++; return true })
	nodes := []parser.Node{{Name: "dead", Protocol: parser.ProtoSOCKS, Server: "127.0.0.1", Port: 1}}
	res, err := b.Probe(context.Background(), ProbeTCP, nodes)
	if err != nil {
		t.Fatal(err)
	}
	if protected == 0 {
		t.Fatal("probe socket was not protected")
	}
	if res.Results[0].ErrorKind != probe.ErrKindRefused {
		t.Fatalf("error_kind = %q, want refused (%+v)", res.Results[0].ErrorKind, res.Results[0])
	}
}

// TestBridgeStartTunDefaultsAndroidPlatform: settings without a
// platform started via StartTun must build the Android config shape
// (bootstrap DNS, no mixed inbound), and tun-disabled settings fail.
func TestBridgeStartTunDefaultsAndroidPlatform(t *testing.T) {
	engine := &fakeTrafficEngine{}
	b := New(engine)
	settingsJSON := []byte(`{"mode":"manual","nodes":[{"name":"S","protocol":"socks","server":"127.0.0.1","port":1080}]}`)
	if err := b.StartTun(context.Background(), 42, settingsJSON); err != nil {
		t.Fatal(err)
	}
	config := string(engine.config)
	for _, want := range []string{`"type": "udp"`, `"dns_mode": "hijack"`, `"mtu": 1500`} {
		if !strings.Contains(config, want) {
			t.Fatalf("android tun config missing %q:\n%s", want, config)
		}
	}
	if err := b.Stop(); err != nil {
		t.Fatal(err)
	}
	disabled := []byte(`{"mode":"manual","tun":{"enabled":false},"nodes":[{"name":"S","protocol":"socks","server":"127.0.0.1","port":1080}]}`)
	err := b.StartTun(context.Background(), 42, disabled)
	var berr *Error
	if !errors.As(err, &berr) || berr.Code != "tun_disabled" {
		t.Fatalf("tun-disabled StartTun: %v", err)
	}
}

// blockingEngine blocks Start until released.
type blockingEngine struct {
	fakeEngine
	release chan struct{}
	entered chan struct{}
}

func (f *blockingEngine) Start(_ context.Context, config []byte) error {
	close(f.entered)
	<-f.release
	return f.fakeEngine.Start(context.Background(), config)
}

// TestBridgeStopWaitsForInFlightStart: Stop during a slow start must
// not return success and then let the engine come up afterwards.
func TestBridgeStopWaitsForInFlightStart(t *testing.T) {
	engine := &blockingEngine{release: make(chan struct{}), entered: make(chan struct{})}
	b := New(engine)
	startErr := make(chan error, 1)
	go func() { startErr <- b.StartWithSettings(context.Background(), testSettings()) }()
	<-engine.entered
	stopErr := make(chan error, 1)
	go func() { stopErr <- b.Stop() }()
	select {
	case err := <-stopErr:
		t.Fatalf("Stop returned during in-flight start: %v", err)
	case <-time.After(100 * time.Millisecond):
	}
	close(engine.release)
	if err := <-startErr; err != nil {
		t.Fatal(err)
	}
	if err := <-stopErr; err != nil {
		t.Fatal(err)
	}
	if b.Status().Running || engine.started {
		t.Fatal("engine should be stopped after Stop waited out the start")
	}
}

type failingEngine struct{ err error }

func (f failingEngine) Start(context.Context, []byte) error { return f.err }
func (f failingEngine) Stop() error                         { return nil }
func (f failingEngine) SwitchNode(string) error             { return nil }
func (f failingEngine) LastStartDegraded() bool             { return false }

// TestBridgeStartErrorStructuredAndRecorded: engine failures surface
// with a stable code (not internal_error) and are recorded in Status
// for connect diagnostics.
func TestBridgeStartErrorStructuredAndRecorded(t *testing.T) {
	config := []byte(`{"outbounds":[{"type":"direct","tag":"direct"}],"route":{"final":"direct"}}`)
	for _, tc := range []struct {
		err  error
		code string
	}{
		{errors.New("creating sing-box instance: create network monitor: netlink banned"), "core_start_failed"},
		{errors.New("core_start_timeout: sing-box start did not finish"), "core_start_timeout"},
		{errors.New("already_running: sing-box engine already running"), "already_running"},
	} {
		b := New(failingEngine{err: tc.err})
		err := b.Start(context.Background(), config)
		var structured *Error
		if !errors.As(err, &structured) || structured.Code != tc.code {
			t.Fatalf("err %v: want code %s, got %v", tc.err, tc.code, err)
		}
		st := b.Status()
		if st.Running || st.LastErrorCode != tc.code || st.LastError == "" {
			t.Fatalf("status diagnostics not recorded: %+v", st)
		}
	}
}
