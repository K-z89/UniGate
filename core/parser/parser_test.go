package parser

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/base64"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

const testUUID = "11111111-2222-3333-4444-555555555555"

func wgKey(b byte) string {
	return base64.StdEncoding.EncodeToString(bytes.Repeat([]byte{b}, 32))
}

func TestParseVLESSRealityVision(t *testing.T) {
	raw := "vless://" + testUUID + "@example.com:443?encryption=none&flow=xtls-rprx-vision" +
		"&security=reality&sni=www.microsoft.com&fp=chrome&pbk=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA" +
		"&sid=0123abcd&spx=%2F&type=tcp&headerType=none#My%20Node"
	res, err := Parse(raw)
	if err != nil {
		t.Fatal(err)
	}
	if res.Kind != KindURI || len(res.Nodes) != 1 {
		t.Fatalf("kind=%s nodes=%d", res.Kind, len(res.Nodes))
	}
	n := res.Nodes[0]
	if n.Protocol != ProtoVLESS || n.Flow != "xtls-rprx-vision" || n.Name != "My Node" {
		t.Fatalf("unexpected node %+v", n)
	}
	if n.TLS == nil || n.TLS.Reality == nil || !n.TLS.Reality.Enabled ||
		n.TLS.Reality.ShortID != "0123abcd" || n.TLS.ServerName != "www.microsoft.com" ||
		n.TLS.Fingerprint != "chrome" {
		t.Fatalf("reality params lost: %+v", n.TLS)
	}
}

func TestParseVLESSTransports(t *testing.T) {
	cases := []struct {
		raw       string
		transport string
		check     func(Node) bool
	}{
		{"vless://" + testUUID + "@h.example:443?type=ws&security=tls&sni=h.example&path=%2Fws&host=cdn.example&alpn=h2,http%2F1.1#ws",
			"ws", func(n Node) bool {
				return n.Transport.Path == "/ws" && n.Transport.Host == "cdn.example" && len(n.TLS.ALPN) == 2
			}},
		{"vless://" + testUUID + "@h.example:443?type=grpc&security=tls&sni=h.example&serviceName=gun#grpc",
			"grpc", func(n Node) bool { return n.Transport.ServiceName == "gun" }},
		{"vless://" + testUUID + "@h.example:443?type=xhttp&security=tls&sni=h.example&path=%2Fx&mode=stream-one#xhttp",
			"xhttp", func(n Node) bool { return n.Transport.Path == "/x" && n.Transport.Mode == "stream-one" }},
		{"vless://" + testUUID + "@h.example:443?type=splithttp&security=tls&path=%2Fs#split",
			"xhttp", func(n Node) bool { return n.Transport.Path == "/s" }},
		{"vless://" + testUUID + "@h.example:443?type=httpupgrade&security=tls&path=%2Fup&host=cdn.example#up",
			"httpupgrade", func(n Node) bool { return n.Transport.Path == "/up" }},
	}
	for _, c := range cases {
		n, err := ParseURI(c.raw)
		if err != nil {
			t.Fatalf("%s: %v", c.transport, err)
		}
		if n.Transport.Type != c.transport || !c.check(n) {
			t.Fatalf("%s: bad transport %+v tls %+v", c.transport, n.Transport, n.TLS)
		}
	}
}

func TestParseVMess(t *testing.T) {
	payload := fmt.Sprintf(`{"v":"2","ps":"VM Node","add":"vm.example","port":"443","id":%q,`+
		`"aid":"0","scy":"auto","net":"ws","type":"none","host":"cdn.example","path":"/vm",`+
		`"tls":"tls","sni":"vm.example","alpn":"h2","fp":"chrome"}`, testUUID)
	raw := "vmess://" + base64.StdEncoding.EncodeToString([]byte(payload))
	n, err := ParseURI(raw)
	if err != nil {
		t.Fatal(err)
	}
	if n.Name != "VM Node" || n.Server != "vm.example" || n.Port != 443 ||
		n.Transport.Type != "ws" || n.Transport.Path != "/vm" ||
		n.TLS == nil || n.TLS.ServerName != "vm.example" {
		t.Fatalf("unexpected vmess node %+v", n)
	}
}

func TestParseTrojanSSHy2TuicSocksHTTP(t *testing.T) {
	trojan, err := ParseURI("trojan://secret@tr.example:443?sni=tr.example&type=ws&path=%2Ft#Trojan")
	if err != nil || trojan.Password != "secret" || trojan.Transport.Type != "ws" || trojan.TLS == nil {
		t.Fatalf("trojan: %+v err=%v", trojan, err)
	}

	// SIP002
	userinfo := base64.RawURLEncoding.EncodeToString([]byte("aes-256-gcm:sspass"))
	ss, err := ParseURI("ss://" + userinfo + "@ss.example:8388#SS")
	if err != nil || ss.Method != "aes-256-gcm" || ss.Password != "sspass" || ss.Port != 8388 {
		t.Fatalf("ss sip002: %+v err=%v", ss, err)
	}
	// Legacy
	legacy := base64.StdEncoding.EncodeToString([]byte("chacha20-ietf-poly1305:legacypass@ss2.example:443"))
	ss2, err := ParseURI("ss://" + legacy + "#Legacy")
	if err != nil || ss2.Method != "chacha20-ietf-poly1305" || ss2.Server != "ss2.example" || ss2.Name != "Legacy" {
		t.Fatalf("ss legacy: %+v err=%v", ss2, err)
	}
	// SIP002 plain userinfo (2022 method)
	ss3, err := ParseURI("ss://2022-blake3-aes-128-gcm:cGFzc3dvcmQ%3D@ss3.example:8388#SS2022")
	if err != nil || ss3.Method != "2022-blake3-aes-128-gcm" {
		t.Fatalf("ss 2022: %+v err=%v", ss3, err)
	}

	hy2, err := ParseURI("hy2://hy2pass@hy.example:443?sni=hy.example&insecure=1&obfs=salamander&obfs-password=obfspw#HY2")
	if err != nil || hy2.Protocol != ProtoHysteria2 || hy2.Password != "hy2pass" ||
		hy2.Extra["obfs"] != "salamander" || !hy2.TLS.Insecure {
		t.Fatalf("hy2: %+v err=%v", hy2, err)
	}

	tuic, err := ParseURI("tuic://" + testUUID + ":tuicpass@tuic.example:443?congestion_control=bbr&udp_relay_mode=native&alpn=h3&sni=tuic.example#TUIC")
	if err != nil || tuic.UUID != testUUID || tuic.Password != "tuicpass" ||
		tuic.Extra["congestion_control"] != "bbr" {
		t.Fatalf("tuic: %+v err=%v", tuic, err)
	}

	socks, err := ParseURI("socks://user:pass@socks.example:1080#Socks")
	if err != nil || socks.Username != "user" || socks.Password != "pass" || socks.Extra["version"] != "5" {
		t.Fatalf("socks: %+v err=%v", socks, err)
	}

	httpProxy, err := ParseURI("http://user:pass@proxy.example:8080#HTTP")
	if err != nil || httpProxy.Protocol != ProtoHTTP || httpProxy.Port != 8080 {
		t.Fatalf("http: %+v err=%v", httpProxy, err)
	}
	// http with userinfo auto-detects as node, without as subscription.
	res, err := Parse("http://user:pass@proxy.example:8080#HTTP")
	if err != nil || res.Kind != KindURI {
		t.Fatalf("http autodetect: %+v err=%v", res, err)
	}
	res, err = Parse("https://panel.example/sub/abc123")
	if err != nil || res.Kind != KindSubscriptionURL || res.Subscription.URL == "" {
		t.Fatalf("subscription autodetect: %+v err=%v", res, err)
	}
}

func TestParseWGURIAndMTProto(t *testing.T) {
	raw := "wg://" + wgKey(1) + "@wg.example:51820?publickey=" + wgKey(2) +
		"&address=10.0.0.2/32&mtu=1280&reserved=1,2,3#WG"
	n, err := ParseURI(raw)
	if err != nil {
		t.Fatal(err)
	}
	if n.Protocol != ProtoWireGuard || n.WireGuard == nil || len(n.WireGuard.Peers) != 1 ||
		n.WireGuard.Peers[0].Reserved[2] != 3 || n.WireGuard.MTU != 1280 {
		t.Fatalf("wg uri: %+v", n)
	}

	res, err := Parse("tg://proxy?server=mt.example&port=443&secret=ee0123456789abcdef0123456789abcdef")
	if err != nil || res.Kind != KindMTProto || len(res.MTProto) != 1 || res.MTProto[0].Port != 443 {
		t.Fatalf("mtproto: %+v err=%v", res, err)
	}
	if _, err := ParseURI("tg://proxy?server=mt.example&port=443&secret=ee0123456789abcdef0123456789abcdef"); err == nil {
		t.Fatal("ParseURI should reject tg://")
	}
}

func wgConfText() string {
	return fmt.Sprintf(`[Interface]
PrivateKey = %s
Address = 10.7.0.2/32, fd00::2/128
DNS = 1.1.1.1
MTU = 1280

[Peer]
PublicKey = %s
PresharedKey = %s
Endpoint = wg.example:51820
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
Reserved = 4,5,6
`, wgKey(1), wgKey(2), wgKey(3))
}

func TestParseWireGuardConf(t *testing.T) {
	res, err := Parse(wgConfText())
	if err != nil {
		t.Fatal(err)
	}
	if res.Kind != KindWireGuardConf || len(res.Nodes) != 1 {
		t.Fatalf("kind=%s", res.Kind)
	}
	n := res.Nodes[0]
	if n.Server != "wg.example" || n.Port != 51820 || n.WireGuard.MTU != 1280 ||
		len(n.WireGuard.Address) != 2 || n.WireGuard.Peers[0].PersistentKeepalive != 25 ||
		n.WireGuard.Peers[0].Reserved[0] != 4 {
		t.Fatalf("wg conf: %+v", n.WireGuard)
	}
	if _, err := ParseWireGuardConf("[Interface]\nPrivateKey = bogus\n", "x"); err == nil {
		t.Fatal("invalid conf should fail")
	}
}

func makeZip(t *testing.T, entries map[string]string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for name, content := range entries {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := w.Write([]byte(content)); err != nil {
			t.Fatal(err)
		}
	}
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	return buf.Bytes()
}

func TestParseWireGuardZip(t *testing.T) {
	data := makeZip(t, map[string]string{
		"server-a.conf": wgConfText(),
		"notes.txt":     "ignore me",
	})
	res, err := ParseBytes(data)
	if err != nil {
		t.Fatal(err)
	}
	if res.Kind != KindWireGuardZip || len(res.Nodes) != 1 || res.Nodes[0].Name != "server-a" {
		t.Fatalf("zip: %+v", res)
	}
}

func TestZipSlipRejected(t *testing.T) {
	for _, name := range []string{"../evil.conf", "/abs/evil.conf", "a/../../evil.conf", `..\..\evil.conf`} {
		data := makeZip(t, map[string]string{name: wgConfText()})
		if _, err := ParseWireGuardZip(data); err == nil {
			t.Fatalf("zip-slip %q not rejected", name)
		} else if pe, ok := err.(*Error); !ok || pe.Code != "zip_slip" {
			t.Fatalf("zip-slip %q: wrong error %v", name, err)
		}
	}
}

func TestZipBombAndLimits(t *testing.T) {
	// Highly compressible entry above ratio-min size but below entry cap:
	// ratio check must trigger.
	bomb := strings.Repeat("A", 200<<10)
	data := makeZip(t, map[string]string{"bomb.conf": bomb})
	if _, err := ParseWireGuardZip(data); err == nil {
		t.Fatal("zip bomb not rejected")
	} else if pe, ok := err.(*Error); !ok || (pe.Code != "zip_bomb" && pe.Code != "zip_entry_too_large") {
		t.Fatalf("zip bomb: wrong error %v", err)
	}
	// Oversized entry.
	big := makeZip(t, map[string]string{"big.conf": strings.Repeat("x", MaxZipEntrySize+1)})
	if _, err := ParseWireGuardZip(big); err == nil {
		t.Fatal("oversized entry not rejected")
	}
	// Too many entries.
	entries := map[string]string{}
	for i := 0; i < MaxZipEntries+1; i++ {
		entries[fmt.Sprintf("n%03d.conf", i)] = wgConfText()
	}
	if _, err := ParseWireGuardZip(makeZip(t, entries)); err == nil {
		t.Fatal("too many entries not rejected")
	}
}

func TestParseBase64AndURIList(t *testing.T) {
	list := "trojan://pw@a.example:443#A\n" +
		"socks://b.example:1080#B\n" +
		"tg://proxy?server=mt.example&port=443&secret=ee0123456789abcdef0123456789abcdef\n"
	res, err := Parse(list)
	if err != nil || res.Kind != KindURIList || len(res.Nodes) != 2 || len(res.MTProto) != 1 {
		t.Fatalf("uri list: %+v err=%v", res, err)
	}
	encoded := base64.StdEncoding.EncodeToString([]byte(list))
	res, err = Parse(encoded)
	if err != nil || res.Kind != KindBase64 || len(res.Nodes) != 2 {
		t.Fatalf("base64: %+v err=%v", res, err)
	}
	// Wrapped base64 (76-col) also works.
	var wrapped strings.Builder
	for i := 0; i < len(encoded); i += 76 {
		end := min(i+76, len(encoded))
		wrapped.WriteString(encoded[i:end] + "\n")
	}
	res, err = Parse(wrapped.String())
	if err != nil || len(res.Nodes) != 2 {
		t.Fatalf("wrapped base64: %+v err=%v", res, err)
	}
}

func TestFetchSubscription(t *testing.T) {
	body := base64.StdEncoding.EncodeToString([]byte(
		"vless://" + testUUID + "@sub.example:443?security=tls&sni=sub.example&type=ws&path=%2F#SubNode\n"))
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !strings.HasPrefix(r.UserAgent(), "UniGate/") {
			t.Errorf("unexpected UA %q", r.UserAgent())
		}
		w.Header().Set("Subscription-Userinfo", "upload=100; download=200; total=10000; expire=1893456000")
		w.Header().Set("Profile-Title", "base64:"+base64.StdEncoding.EncodeToString([]byte("My Subscription")))
		w.Header().Set("Profile-Update-Interval", "12")
		w.Header().Set("Support-Url", "https://support.example")
		w.Header().Set("Profile-Web-Page-Url", "https://panel.example")
		fmt.Fprint(w, body)
	}))
	defer srv.Close()

	res, err := FetchSubscription(context.Background(), srv.URL+"/sub", nil)
	if err != nil {
		t.Fatal(err)
	}
	if len(res.Nodes) != 1 || res.Nodes[0].Name != "SubNode" {
		t.Fatalf("nodes: %+v", res.Nodes)
	}
	m := res.Subscription
	if m == nil || m.Title != "My Subscription" || m.Upload != 100 || m.Download != 200 ||
		m.Total != 10000 || m.Expire != 1893456000 || m.UpdateInterval != 12 ||
		m.SupportURL != "https://support.example" || m.WebPageURL != "https://panel.example" {
		t.Fatalf("meta: %+v", m)
	}
}

func TestFetchSubscriptionClashBody(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		fmt.Fprint(w, clashSample)
	}))
	defer srv.Close()
	res, err := FetchSubscription(context.Background(), srv.URL, nil)
	if err != nil || res.Kind != KindClashYAML || len(res.Nodes) != 4 {
		t.Fatalf("clash sub: kind=%s nodes=%d err=%v", res.Kind, len(res.Nodes), err)
	}
}

var clashSample = fmt.Sprintf(`
proxies:
  - name: "Clash VLESS"
    type: vless
    server: cv.example
    port: 443
    uuid: %s
    flow: xtls-rprx-vision
    network: tcp
    tls: true
    servername: www.microsoft.com
    client-fingerprint: chrome
    reality-opts:
      public-key: AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA
      short-id: 0123abcd
  - name: "Clash SS"
    type: ss
    server: css.example
    port: "8388"
    cipher: aes-256-gcm
    password: sspass
    udp: true
  - name: "Clash HY2"
    type: hysteria2
    server: chy.example
    port: 443
    password: hy2pass
    sni: chy.example
    obfs: salamander
    obfs-password: obfspw
  - name: "Clash WG"
    type: wireguard
    server: cwg.example
    port: 51820
    private-key: %s
    public-key: %s
    ip: 10.0.0.2
    mtu: 1280
  - name: "Unsupported"
    type: snell
    server: x.example
    port: 443
`, testUUID, wgKey(1), wgKey(2))

func TestParseClashYAML(t *testing.T) {
	res, err := Parse(clashSample)
	if err != nil {
		t.Fatal(err)
	}
	if res.Kind != KindClashYAML || len(res.Nodes) != 4 || len(res.Warnings) != 1 {
		t.Fatalf("kind=%s nodes=%d warnings=%v", res.Kind, len(res.Nodes), res.Warnings)
	}
	vless := res.Nodes[0]
	if vless.TLS == nil || vless.TLS.Reality == nil || vless.Flow != "xtls-rprx-vision" {
		t.Fatalf("clash vless: %+v", vless)
	}
	wg := res.Nodes[3]
	if wg.WireGuard == nil || wg.WireGuard.Address[0] != "10.0.0.2/32" {
		t.Fatalf("clash wg: %+v", wg)
	}
}

func TestParseSingBoxJSON(t *testing.T) {
	sample := fmt.Sprintf(`{
	  "outbounds": [
	    {"type":"direct","tag":"direct"},
	    {"type":"selector","tag":"proxy","outbounds":["vless-out"]},
	    {"type":"vless","tag":"vless-out","server":"sb.example","server_port":443,
	     "uuid":%q,"flow":"xtls-rprx-vision",
	     "tls":{"enabled":true,"server_name":"www.microsoft.com",
	            "utls":{"enabled":true,"fingerprint":"chrome"},
	            "reality":{"enabled":true,"public_key":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","short_id":"0123abcd"}},
	     "transport":{"type":"ws","path":"/ws","headers":{"Host":"cdn.example"}}},
	    {"type":"hysteria2","tag":"hy2-out","server":"hy.example","server_port":443,
	     "password":"pw","obfs":{"type":"salamander","password":"obfs"},
	     "tls":{"enabled":true,"server_name":"hy.example"}}
	  ],
	  "endpoints": [
	    {"type":"wireguard","tag":"wg-ep","mtu":1280,"address":["10.0.0.2/32"],
	     "private_key":%q,
	     "peers":[{"address":"wg.example","port":51820,"public_key":%q,
	               "allowed_ips":["0.0.0.0/0"],"persistent_keepalive_interval":25,
	               "reserved":[1,2,3]}]}
	  ]
	}`, testUUID, wgKey(1), wgKey(2))
	res, err := Parse(sample)
	if err != nil {
		t.Fatal(err)
	}
	if res.Kind != KindSingBoxJSON || len(res.Nodes) != 3 {
		t.Fatalf("kind=%s nodes=%d warnings=%v", res.Kind, len(res.Nodes), res.Warnings)
	}
	if res.Nodes[0].TLS.Reality.ShortID != "0123abcd" || res.Nodes[0].Transport.Host != "cdn.example" {
		t.Fatalf("singbox vless: %+v", res.Nodes[0])
	}
	if res.Nodes[2].WireGuard.Peers[0].Reserved[1] != 2 {
		t.Fatalf("singbox wg endpoint: %+v", res.Nodes[2].WireGuard)
	}
}

func TestParseRejectsGarbage(t *testing.T) {
	for _, in := range []string{"", "hello world", "vless://not-a-uuid@h.example:443", "ss://@@@"} {
		if _, err := Parse(in); err == nil {
			t.Fatalf("input %q should fail", in)
		}
	}
}
