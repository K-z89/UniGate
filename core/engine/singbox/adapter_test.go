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

func TestWithAutoDetectInterface(t *testing.T) {
	out, err := withAutoDetectInterface([]byte(`{"outbounds":[],"route":{"final":"direct"}}`))
	if err != nil {
		t.Fatal(err)
	}
	var config map[string]any
	if err := json.Unmarshal(out, &config); err != nil {
		t.Fatal(err)
	}
	route := config["route"].(map[string]any)
	if route["auto_detect_interface"] != true || route["final"] != "direct" {
		t.Fatalf("route: %v", route)
	}
	out, err = withAutoDetectInterface([]byte(`{"outbounds":[]}`))
	if err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(out, &config); err != nil {
		t.Fatal(err)
	}
	if config["route"].(map[string]any)["auto_detect_interface"] != true {
		t.Fatalf("config: %v", config)
	}
	if _, err := withAutoDetectInterface([]byte(`not json`)); err == nil {
		t.Fatal("invalid JSON should fail")
	}
}
