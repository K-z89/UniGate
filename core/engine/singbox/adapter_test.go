//go:build with_singbox

package singbox

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/binary"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"testing"
	"time"

	"github.com/Mrzinex/UniGate/core/configbuilder"
	"github.com/Mrzinex/UniGate/core/parser"
)

const uuid = "11111111-2222-3333-4444-555555555555"

func wgKey(b byte) string {
	return base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{b}, 32))
}

func nodes(t *testing.T) []parser.Node {
	t.Helper()
	var out []parser.Node
	for _, uri := range []string{
		"vless://" + uuid + "@v.example:443?flow=xtls-rprx-vision&security=reality&sni=www.microsoft.com&fp=chrome&pbk=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA&sid=0123abcd&type=tcp#VLESS",
		"vless://" + uuid + "@w.example:443?type=ws&security=tls&sni=w.example&path=%2Fws&host=cdn.example#WS",
		"trojan://pw@tr.example:443?sni=tr.example#Trojan",
		"hy2://pw@hy.example:443?sni=hy.example&obfs=salamander&obfs-password=obfs#HY2",
		"tuic://" + uuid + ":pw@tuic.example:443?congestion_control=bbr&sni=tuic.example#TUIC",
		"socks://127.0.0.1:1080#Socks",
	} {
		n, err := parser.ParseURI(uri)
		if err != nil {
			t.Fatal(err)
		}
		out = append(out, n)
	}
	ssUser := base64.RawURLEncoding.EncodeToString([]byte("aes-256-gcm:pw"))
	ss, err := parser.ParseURI("ss://" + ssUser + "@ss.example:8388#SS")
	if err != nil {
		t.Fatal(err)
	}
	out = append(out, ss)
	out = append(out, parser.Node{
		Name: "WG", Protocol: parser.ProtoWireGuard, Server: "wg.example", Port: 51820,
		WireGuard: &parser.WGConfig{
			PrivateKey: wgKey(1), Address: []string{"10.0.0.2/32"}, MTU: 1280,
			Peers: []parser.WGPeer{{
				PublicKey: wgKey(2), Endpoint: "wg.example:51820",
				AllowedIPs: []string{"0.0.0.0/0", "::/0"}, PersistentKeepalive: 25,
			}},
		},
	})
	return out
}

func warpSettings(mode string) configbuilder.WarpSettings {
	return configbuilder.WarpSettings{
		Enabled: true, Mode: mode, PrivateKey: wgKey(3),
		Addresses:     []string{"172.16.0.2/32"},
		PeerPublicKey: wgKey(4), Endpoint: "engage.cloudflareclient.com:2408",
		Reserved: []int{1, 2, 3},
	}
}

// TestBuiltConfigsParseInSingBox feeds every builder mode through sing-box's
// own strict option parser.
func TestBuiltConfigsParseInSingBox(t *testing.T) {
	if !Available {
		t.Fatal("adapter should report Available under with_singbox")
	}
	cases := map[string]configbuilder.Settings{
		"manual":    {Mode: configbuilder.ModeManual, Nodes: nodes(t)},
		"autopilot": {Mode: configbuilder.ModeAutopilot, Nodes: nodes(t)},
		"gaming":    {Mode: configbuilder.ModeManual, Nodes: nodes(t), Gaming: true},
		"warp-all": {Mode: configbuilder.ModeManual, Nodes: nodes(t),
			Warp: warpSettings(configbuilder.WarpAll)},
		"warp-smart": {Mode: configbuilder.ModeAutopilot, Nodes: nodes(t),
			Warp: warpSettings(configbuilder.WarpSmart)},
		"android": {Mode: configbuilder.ModeManual, Platform: "android", Nodes: nodes(t),
			Routing: configbuilder.RoutingSettings{BypassIran: true, BypassPrivate: true}},
		"routing": {Mode: configbuilder.ModeManual, Nodes: nodes(t),
			Routing: configbuilder.RoutingSettings{
				BypassIran: true, BypassPrivate: true, AdBlock: true,
				DirectDomains: []string{"direct.example"},
				BlockIPs:      []string{"203.0.113.0/24"},
			},
			SplitTunnel: configbuilder.SplitTunnelSettings{
				ExcludePackages: []string{"ir.bank.app"},
			}},
	}
	for name, settings := range cases {
		res, err := configbuilder.Build(settings)
		if err != nil {
			t.Fatalf("%s build: %v", name, err)
		}
		if err := ValidateConfig(res.Config); err != nil {
			t.Fatalf("%s: sing-box rejected built config: %v\n%s", name, err, res.Config)
		}
	}
}

func TestEngineStartSwitchStop(t *testing.T) {
	tunOff := false
	res, err := configbuilder.Build(configbuilder.Settings{
		Mode: configbuilder.ModeManual, MixedPort: 18099,
		CacheFilePath: t.TempDir() + "/cache.db",
		TUN:           configbuilder.TUNSettings{Enabled: &tunOff},
		Nodes: []parser.Node{
			{Name: "A", Protocol: parser.ProtoSOCKS, Server: "127.0.0.1", Port: 1080},
			{Name: "B", Protocol: parser.ProtoSOCKS, Server: "127.0.0.1", Port: 1081},
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	engine := New()
	if err := engine.Start(context.Background(), res.Config); err != nil {
		t.Fatal(err)
	}
	defer engine.Stop()
	if err := engine.SwitchNode("B"); err != nil {
		t.Fatal(err)
	}
	if err := engine.SwitchNode("missing"); err == nil {
		t.Fatal("switch to missing tag should fail")
	}
	if err := engine.Stop(); err != nil {
		t.Fatal(err)
	}
	if err := engine.Stop(); err != nil {
		t.Fatal("double stop should be a no-op")
	}
}

// minimal SOCKS5 no-auth CONNECT server for the RealDelay integration test.
func startSocks5(t *testing.T) int {
	t.Helper()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { ln.Close() })
	go func() {
		for {
			conn, err := ln.Accept()
			if err != nil {
				return
			}
			go handleSocks5(conn)
		}
	}()
	_, portStr, _ := net.SplitHostPort(ln.Addr().String())
	port, _ := strconv.Atoi(portStr)
	return port
}

func handleSocks5(conn net.Conn) {
	defer conn.Close()
	buf := make([]byte, 512)
	if _, err := io.ReadFull(conn, buf[:2]); err != nil {
		return
	}
	if _, err := io.ReadFull(conn, buf[:int(buf[1])]); err != nil {
		return
	}
	conn.Write([]byte{5, 0}) // no auth
	if _, err := io.ReadFull(conn, buf[:4]); err != nil {
		return
	}
	var host string
	switch buf[3] {
	case 1:
		if _, err := io.ReadFull(conn, buf[:4]); err != nil {
			return
		}
		host = net.IP(buf[:4]).String()
	case 3:
		if _, err := io.ReadFull(conn, buf[:1]); err != nil {
			return
		}
		n := int(buf[0])
		if _, err := io.ReadFull(conn, buf[:n]); err != nil {
			return
		}
		host = string(buf[:n])
	default:
		return
	}
	if _, err := io.ReadFull(conn, buf[:2]); err != nil {
		return
	}
	port := binary.BigEndian.Uint16(buf[:2])
	upstream, err := net.Dial("tcp", net.JoinHostPort(host, fmt.Sprint(port)))
	if err != nil {
		conn.Write([]byte{5, 5, 0, 1, 0, 0, 0, 0, 0, 0})
		return
	}
	defer upstream.Close()
	conn.Write([]byte{5, 0, 0, 1, 127, 0, 0, 1, 0, 0})
	go io.Copy(upstream, conn)
	io.Copy(conn, upstream)
}

func TestRealDelayThroughLocalSocks(t *testing.T) {
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer target.Close()
	socksPort := startSocks5(t)
	node := parser.Node{
		Name: "local-socks", Protocol: parser.ProtoSOCKS,
		Server: "127.0.0.1", Port: socksPort,
	}
	engine := New()
	ms, err := engine.RealDelay(context.Background(), node, target.URL+"/generate_204")
	if err != nil {
		t.Fatal(err)
	}
	if ms < 0 {
		t.Fatalf("delay = %d", ms)
	}
	t.Logf("real delay via local socks: %dms", ms)
}

// TestTrafficTotalsCountRealBytes runs a real sing-box instance with a
// mixed inbound and direct outbound, pushes an HTTP request through it,
// and asserts the tracker counted real uplink/downlink bytes.
func TestTrafficTotalsCountRealBytes(t *testing.T) {
	payload := bytes.Repeat([]byte("unigate-traffic-"), 512) // 8192 bytes
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		w.WriteHeader(http.StatusOK)
		w.Write(body)
	}))
	defer target.Close()

	// Reserve a free port for the mixed inbound.
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	mixedPort := ln.Addr().(*net.TCPAddr).Port
	ln.Close()

	config := fmt.Sprintf(`{
		"log": {"level": "error", "timestamp": false},
		"dns": {"servers": [{"type": "local", "tag": "dns-local"}], "final": "dns-local"},
		"inbounds": [{"type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": %d}],
		"outbounds": [{"type": "direct", "tag": "direct"}],
		"route": {"final": "direct"}
	}`, mixedPort)
	engine := New()
	if _, _, ok := engine.TrafficTotals(); ok {
		t.Fatal("totals should be unavailable before start")
	}
	if err := engine.Start(context.Background(), []byte(config)); err != nil {
		t.Fatal(err)
	}
	defer engine.Stop()

	proxyURL := &url.URL{Scheme: "http", Host: fmt.Sprintf("127.0.0.1:%d", mixedPort)}
	client := &http.Client{
		Transport: &http.Transport{Proxy: http.ProxyURL(proxyURL)},
		Timeout:   15 * time.Second,
	}
	resp, err := client.Post(target.URL+"/echo", "application/octet-stream", bytes.NewReader(payload))
	if err != nil {
		t.Fatal(err)
	}
	echoed, err := io.ReadAll(resp.Body)
	resp.Body.Close()
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(echoed, payload) {
		t.Fatalf("echo mismatch: got %d bytes want %d", len(echoed), len(payload))
	}

	up, down, ok := engine.TrafficTotals()
	if !ok {
		t.Fatal("totals should be available while running")
	}
	// Uplink carries the request (headers + 8192B body), downlink the
	// response (headers + 8192B body). Both must exceed the payload.
	if up < int64(len(payload)) || down < int64(len(payload)) {
		t.Fatalf("counted up=%d down=%d, want both >= %d", up, down, len(payload))
	}
	t.Logf("counted uplink=%d downlink=%d for %dB echo", up, down, len(payload))

	if err := engine.Stop(); err != nil {
		t.Fatal(err)
	}
	if _, _, ok := engine.TrafficTotals(); ok {
		t.Fatal("totals should be unavailable after stop")
	}
}

func TestNormalizeTunConfig(t *testing.T) {
	raw := []byte(`{
		"dns": {"servers": [{"type": "local", "tag": "dns-local", "detour": "direct"}], "final": "dns-local"},
		"inbounds": [{"type": "tun", "tag": "tun-in", "address": ["172.19.0.1/30"], "mtu": 9000, "stack": "gvisor"}],
		"outbounds": [{"type": "direct", "tag": "direct"}],
		"route": {"final": "direct"},
		"experimental": {"cache_file": {"enabled": true}}
	}`)
	out, err := normalizeTunConfig(raw, true)
	if err != nil {
		t.Fatal(err)
	}
	var config map[string]any
	if err := json.Unmarshal(out, &config); err != nil {
		t.Fatal(err)
	}
	if config["route"].(map[string]any)["auto_detect_interface"] != true {
		t.Fatalf("route: %v", config["route"])
	}
	server := config["dns"].(map[string]any)["servers"].([]any)[0].(map[string]any)
	if server["type"] != "udp" || server["server"] != configbuilder.DefaultDNSBootstrapServer {
		t.Fatalf("dns-local not rewritten to bootstrap UDP: %v", server)
	}
	if _, hasExperimental := config["experimental"]; hasExperimental {
		t.Fatalf("path-less cache_file must be dropped: %v", config["experimental"])
	}
	tun := config["inbounds"].([]any)[0].(map[string]any)
	if tun["mtu"].(float64) != 1500 || tun["dns_mode"] != "hijack" {
		t.Fatalf("tun not normalized: %v", tun)
	}
	if err := ValidateConfig(out); err != nil {
		t.Fatalf("normalized config rejected by sing-box: %v", err)
	}

	// Absolute cache path (injected by the Android service) survives;
	// no protector means no forced auto_detect_interface.
	raw = []byte(`{
		"inbounds": [{"type": "tun", "tag": "tun-in", "address": ["172.19.0.1/30"], "mtu": 1500}],
		"outbounds": [{"type": "direct", "tag": "direct"}],
		"route": {"final": "direct"},
		"experimental": {"cache_file": {"enabled": true, "path": "/data/user/0/com.unigate.app/files/cache.db"}}
	}`)
	out, err = normalizeTunConfig(raw, false)
	if err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(out, &config); err != nil {
		t.Fatal(err)
	}
	if _, has := config["route"].(map[string]any)["auto_detect_interface"]; has {
		t.Fatal("auto_detect_interface forced without protector")
	}
	if _, has := config["experimental"]; !has {
		t.Fatal("absolute cache_file path must be kept")
	}

	// No tun inbound is a hard error, never a fake start.
	if _, err := normalizeTunConfig([]byte(`{"outbounds":[]}`), true); err == nil {
		t.Fatal("config without tun inbound should fail")
	}
	if _, err := normalizeTunConfig([]byte(`not json`), true); err == nil {
		t.Fatal("invalid JSON should fail")
	}
}

func TestStripRemoteRuleSets(t *testing.T) {
	res, err := configbuilder.Build(configbuilder.Settings{
		Mode: configbuilder.ModeManual, Platform: "android", Nodes: nodes(t),
		Routing: configbuilder.RoutingSettings{BypassIran: true, BypassPrivate: true},
	})
	if err != nil {
		t.Fatal(err)
	}
	stripped, changed, err := stripRemoteRuleSets(res.Config)
	if err != nil || !changed {
		t.Fatalf("strip: changed=%v err=%v", changed, err)
	}
	var config map[string]any
	if err := json.Unmarshal(stripped, &config); err != nil {
		t.Fatal(err)
	}
	route := config["route"].(map[string]any)
	if _, has := route["rule_set"]; has {
		t.Fatalf("remote rule-sets remain: %v", route["rule_set"])
	}
	rulesJSON, _ := json.Marshal(route["rules"])
	if bytes.Contains(rulesJSON, []byte("geosite-ir")) {
		t.Fatalf("rules referencing stripped sets remain: %s", rulesJSON)
	}
	if route["final"] != "proxy" {
		t.Fatalf("final changed: %v", route["final"])
	}
	if err := ValidateConfig(stripped); err != nil {
		t.Fatalf("stripped config rejected by sing-box: %v", err)
	}
	// Idempotent: nothing left to strip.
	if _, changed, err := stripRemoteRuleSets(stripped); err != nil || changed {
		t.Fatalf("second strip: changed=%v err=%v", changed, err)
	}
}

func TestEphemeralConfigBootstrapDNS(t *testing.T) {
	node := parser.Node{
		Name: "stub", Protocol: parser.ProtoVLESS, Server: "vip.example", Port: 443,
		Raw: "vless://" + uuid + "@vip.example:443?type=ws&security=tls&sni=vip.example&path=%2Fws#WS",
	}
	raw, tag, err := ephemeralConfig(node.Hydrated(), true)
	if err != nil {
		t.Fatal(err)
	}
	var config map[string]any
	if err := json.Unmarshal(raw, &config); err != nil {
		t.Fatal(err)
	}
	route := config["route"].(map[string]any)
	if route["final"] != tag || route["default_domain_resolver"] != "dns-local" ||
		route["auto_detect_interface"] != true {
		t.Fatalf("ephemeral route: %v", route)
	}
	server := config["dns"].(map[string]any)["servers"].([]any)[0].(map[string]any)
	if server["type"] != "udp" {
		t.Fatalf("ephemeral dns must not be type=local: %v", server)
	}
	if _, hasDetour := server["detour"]; hasDetour {
		t.Fatalf("ephemeral dns must not detour to empty direct: %v", server)
	}
	outbound := config["outbounds"].([]any)[0].(map[string]any)
	if outbound["uuid"] != uuid || outbound["transport"] == nil {
		t.Fatalf("ephemeral outbound not hydrated: %v", outbound)
	}
	if err := ValidateConfig(raw); err != nil {
		t.Fatalf("ephemeral config rejected by sing-box: %v", err)
	}
}

// TestAndroidShapedConfigStartsInstance starts (not just parses) an
// Android-shaped built config with the tun inbound removed for the
// test host. Parse-only validation missed sing-box rejecting
// detour:"direct" on the DNS server at transport start, which is
// exactly the class of failure that left Android connected-but-dead.
func TestAndroidShapedConfigStartsInstance(t *testing.T) {
	node, err := parser.ParseURI("vless://" + uuid +
		"@vip.example:443?type=ws&security=tls&sni=vip.example&path=%2Fws&host=vip.example#WS")
	if err != nil {
		t.Fatal(err)
	}
	res, err := configbuilder.Build(configbuilder.Settings{
		Mode: configbuilder.ModeManual, Platform: "android",
		Nodes: []parser.Node{node}, Selected: "WS",
	})
	if err != nil {
		t.Fatal(err)
	}
	var config map[string]any
	if err := json.Unmarshal(res.Config, &config); err != nil {
		t.Fatal(err)
	}
	delete(config, "inbounds") // tun creation needs privileges/platform fd
	raw, err := json.Marshal(config)
	if err != nil {
		t.Fatal(err)
	}
	engine := New()
	if err := engine.Start(context.Background(), raw); err != nil {
		t.Fatalf("android-shaped config failed to start: %v", err)
	}
	if err := engine.Stop(); err != nil {
		t.Fatal(err)
	}
}

// TestPlatformMonitorSkipsNetlink is the v0.1.1 Android regression:
// normalizeTunConfig forces auto_detect_interface (so the protector
// control applies), and sing-box then requires an interface monitor.
// Without a platform monitor it builds a netlink one, which Android
// bans for app uids, and instance creation fails fatally. The
// platform must claim the monitor and its Start must succeed.
func TestPlatformMonitorSkipsNetlink(t *testing.T) {
	platform, err := newTunPlatform(42, func(int) bool { return true })
	if err != nil {
		t.Skipf("tun fd platform unsupported here: %v", err)
	}
	if !platform.UsePlatformDefaultInterfaceMonitor() {
		t.Fatal("platform must provide the default interface monitor; " +
			"otherwise sing-box creates a netlink monitor that Android bans")
	}
	monitor := platform.CreateDefaultInterfaceMonitor(nil)
	if monitor == nil {
		t.Fatal("platform monitor is nil")
	}
	if err := monitor.Start(); err != nil {
		t.Fatalf("monitor Start must not fail (fatal at instance start): %v", err)
	}
	if err := monitor.Close(); err != nil {
		t.Fatal(err)
	}
	if monitor.DefaultInterface() != nil {
		t.Fatal("stub monitor must not invent a default interface")
	}
	monitor.RegisterMyInterface("tun0")
	if got := monitor.MyInterfaces(); len(got) != 1 || got[0] != "tun0" {
		t.Fatalf("MyInterfaces = %v", got)
	}
}

// TestAutoDetectStartAppliesProtector starts a real instance the way
// Android does (auto_detect_interface + platform protector, no tun
// inbound on the test host) and proves outbound dials pass through
// the protector instead of failing instance creation.
func TestAutoDetectStartAppliesProtector(t *testing.T) {
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusNoContent)
	}))
	defer target.Close()
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	mixedPort := ln.Addr().(*net.TCPAddr).Port
	ln.Close()

	protected := make(chan int, 16)
	platform, err := newProtectorPlatform(func(fd int) bool {
		select {
		case protected <- fd:
		default:
		}
		return true
	})
	if err != nil {
		t.Fatal(err)
	}
	if platform == nil {
		t.Skip("protector platform unsupported here (desktop uses native auto-detect)")
	}
	config := fmt.Sprintf(`{
		"log": {"level": "error", "timestamp": false},
		"dns": {"servers": [{"type": "udp", "tag": "dns-local", "server": "1.1.1.1"}], "final": "dns-local"},
		"inbounds": [{"type": "mixed", "tag": "mixed-in", "listen": "127.0.0.1", "listen_port": %d}],
		"outbounds": [{"type": "direct", "tag": "direct"}],
		"route": {"final": "direct", "auto_detect_interface": true, "default_domain_resolver": "dns-local"}
	}`, mixedPort)
	engine := New()
	if err := engine.start(context.Background(), []byte(config), platform); err != nil {
		t.Fatalf("auto_detect + platform protector start failed: %v", err)
	}
	defer engine.Stop()

	proxyURL := &url.URL{Scheme: "http", Host: fmt.Sprintf("127.0.0.1:%d", mixedPort)}
	client := &http.Client{
		Transport: &http.Transport{Proxy: http.ProxyURL(proxyURL)},
		Timeout:   15 * time.Second,
	}
	resp, err := client.Get(target.URL + "/generate_204")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	select {
	case fd := <-protected:
		if fd < 0 {
			t.Fatalf("protector called with bad fd %d", fd)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("protector was never applied to the outbound dial")
	}
}

// TestHangingRuleSetStartDegradesBounded: a remote rule-set whose
// download blackholes must not hang start forever. The first attempt
// times out at ruleSetStartTimeout, then start retries without the
// rule-sets and succeeds degraded, well inside the caller deadline.
func TestHangingRuleSetStartDegradesBounded(t *testing.T) {
	hang := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		<-r.Context().Done()
	}))
	defer hang.Close()

	old := ruleSetStartTimeout
	ruleSetStartTimeout = 500 * time.Millisecond
	defer func() { ruleSetStartTimeout = old }()

	config := fmt.Sprintf(`{
		"log": {"level": "error", "timestamp": false},
		"dns": {"servers": [{"type": "udp", "tag": "dns-local", "server": "1.1.1.1"}], "final": "dns-local"},
		"outbounds": [{"type": "direct", "tag": "direct"}],
		"route": {
			"final": "direct",
			"default_domain_resolver": "dns-local",
			"rules": [{"rule_set": ["hang"], "outbound": "direct"}],
			"rule_set": [{"type": "remote", "tag": "hang", "format": "binary",
				"url": "%s/hang.srs", "download_detour": "direct", "update_interval": "24h"}]
		}
	}`, hang.URL)
	engine := New()
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	started := time.Now()
	if err := engine.Start(ctx, []byte(config)); err != nil {
		t.Fatalf("hanging rule-set start should degrade, got: %v", err)
	}
	defer engine.Stop()
	if elapsed := time.Since(started); elapsed > 15*time.Second {
		t.Fatalf("degraded start took %v, want bounded", elapsed)
	}
	if !engine.LastStartDegraded() {
		t.Fatal("start should report degraded (rule-sets stripped)")
	}
}

// TestNormalizeStripsAutoDetectWithoutProtector: a config-supplied
// auto_detect_interface with no protector reintroduces the fatal
// netlink monitor on Android, so normalization removes it.
func TestNormalizeStripsAutoDetectWithoutProtector(t *testing.T) {
	raw := []byte(`{
		"inbounds": [{"type": "tun", "tag": "tun-in", "address": ["172.19.0.1/30"], "mtu": 1500}],
		"outbounds": [{"type": "direct", "tag": "direct"}],
		"route": {"final": "direct", "auto_detect_interface": true}
	}`)
	out, err := normalizeTunConfig(raw, false)
	if err != nil {
		t.Fatal(err)
	}
	var config map[string]any
	if err := json.Unmarshal(out, &config); err != nil {
		t.Fatal(err)
	}
	if _, has := config["route"].(map[string]any)["auto_detect_interface"]; has {
		t.Fatal("auto_detect_interface must be stripped without a protector")
	}
}
