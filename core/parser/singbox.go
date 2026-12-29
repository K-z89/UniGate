package parser

import (
	"encoding/json"
	"fmt"
	"strconv"
	"strings"
)

type sbTLS struct {
	Enabled    bool     `json:"enabled"`
	ServerName string   `json:"server_name"`
	ALPN       []string `json:"alpn"`
	Insecure   bool     `json:"insecure"`
	UTLS       *struct {
		Enabled     bool   `json:"enabled"`
		Fingerprint string `json:"fingerprint"`
	} `json:"utls"`
	Reality *struct {
		Enabled   bool   `json:"enabled"`
		PublicKey string `json:"public_key"`
		ShortID   string `json:"short_id"`
	} `json:"reality"`
}

type sbTransport struct {
	Type        string            `json:"type"`
	Path        string            `json:"path"`
	Host        json.RawMessage   `json:"host"`
	ServiceName string            `json:"service_name"`
	Headers     map[string]string `json:"headers"`
}

type sbOutbound struct {
	Type       string `json:"type"`
	Tag        string `json:"tag"`
	Server     string `json:"server"`
	ServerPort int    `json:"server_port"`

	UUID     string `json:"uuid"`
	Username string `json:"username"`
	Password string `json:"password"`
	Method   string `json:"method"`
	Flow     string `json:"flow"`
	Network  string `json:"network"`
	Version  string `json:"version"`

	PacketEncoding string `json:"packet_encoding"`
	AlterID        int    `json:"alter_id"`
	Security       string `json:"security"`
	Plugin         string `json:"plugin"`
	PluginOpts     string `json:"plugin_opts"`
	Obfs           *struct {
		Type     string `json:"type"`
		Password string `json:"password"`
	} `json:"obfs"`
	UpMbps            int    `json:"up_mbps"`
	DownMbps          int    `json:"down_mbps"`
	CongestionControl string `json:"congestion_control"`
	UDPRelayMode      string `json:"udp_relay_mode"`
	UDPOverStream     bool   `json:"udp_over_stream"`
	ZeroRTT           bool   `json:"zero_rtt_handshake"`
	Heartbeat         string `json:"heartbeat"`

	TLS       *sbTLS       `json:"tls"`
	Transport *sbTransport `json:"transport"`

	// Legacy wireguard outbound fields.
	PrivateKey string   `json:"private_key"`
	PeerPublic string   `json:"peer_public_key"`
	PreShared  string   `json:"pre_shared_key"`
	LocalAddr  []string `json:"local_address"`
	Reserved   []int    `json:"reserved"`
	MTU        int      `json:"mtu"`
}

type sbEndpoint struct {
	Type       string   `json:"type"`
	Tag        string   `json:"tag"`
	MTU        int      `json:"mtu"`
	Address    []string `json:"address"`
	PrivateKey string   `json:"private_key"`
	Peers      []struct {
		Address             string   `json:"address"`
		Port                int      `json:"port"`
		PublicKey           string   `json:"public_key"`
		PreSharedKey        string   `json:"pre_shared_key"`
		AllowedIPs          []string `json:"allowed_ips"`
		PersistentKeepalive int      `json:"persistent_keepalive_interval"`
		Reserved            []int    `json:"reserved"`
	} `json:"peers"`
}

type sbConfig struct {
	Outbounds []sbOutbound `json:"outbounds"`
	Endpoints []sbEndpoint `json:"endpoints"`
}

// ParseSingBoxJSON parses outbounds (and wireguard endpoints) of a sing-box
// config into Nodes. Group/direct/block/dns outbounds are skipped.
func ParseSingBoxJSON(text string) (Result, error) {
	var cfg sbConfig
	if err := json.Unmarshal([]byte(text), &cfg); err != nil {
		return Result{}, errf("invalid_singbox_json", "cannot parse JSON: %v", err)
	}
	if len(cfg.Outbounds) == 0 && len(cfg.Endpoints) == 0 {
		return Result{}, errf("invalid_singbox_json", "no outbounds or endpoints found")
	}
	res := Result{Kind: KindSingBoxJSON}
	for _, ob := range cfg.Outbounds {
		node, skip, err := sbOutboundToNode(ob)
		if skip {
			continue
		}
		if err != nil {
			res.Warnings = append(res.Warnings, fmt.Sprintf("skipped outbound %q: %v", ob.Tag, err))
			continue
		}
		res.Nodes = append(res.Nodes, node)
	}
	for _, ep := range cfg.Endpoints {
		if ep.Type != "wireguard" {
			res.Warnings = append(res.Warnings, fmt.Sprintf("skipped endpoint %q of type %q", ep.Tag, ep.Type))
			continue
		}
		node, err := sbEndpointToNode(ep)
		if err != nil {
			res.Warnings = append(res.Warnings, fmt.Sprintf("skipped endpoint %q: %v", ep.Tag, err))
			continue
		}
		res.Nodes = append(res.Nodes, node)
	}
	if len(res.Nodes) == 0 {
		return Result{}, errf("invalid_singbox_json", "no supported proxy outbounds in JSON")
	}
	return res, nil
}

func sbTLSConvert(t *sbTLS) *TLS {
	if t == nil || !t.Enabled {
		return nil
	}
	out := &TLS{Enabled: true, ServerName: t.ServerName, ALPN: t.ALPN, Insecure: t.Insecure}
	if t.UTLS != nil && t.UTLS.Enabled {
		out.Fingerprint = t.UTLS.Fingerprint
	}
	if t.Reality != nil && t.Reality.Enabled {
		out.Reality = &Reality{Enabled: true, PublicKey: t.Reality.PublicKey, ShortID: t.Reality.ShortID}
	}
	return out
}

func sbTransportConvert(t *sbTransport) *Transport {
	if t == nil || t.Type == "" {
		return &Transport{Type: "tcp"}
	}
	out := &Transport{Type: t.Type, Path: t.Path, ServiceName: t.ServiceName, Headers: t.Headers}
	if len(t.Host) > 0 {
		var single string
		if err := json.Unmarshal(t.Host, &single); err == nil {
			out.Host = single
		} else {
			var list []string
			if err := json.Unmarshal(t.Host, &list); err == nil && len(list) > 0 {
				out.Host = list[0]
			}
		}
	}
	if out.Host == "" && t.Headers != nil {
		out.Host = t.Headers["Host"]
	}
	return out
}

func sbOutboundToNode(ob sbOutbound) (Node, bool, error) {
	switch ob.Type {
	case "direct", "block", "dns", "selector", "urltest", "tor", "ssh", "shadowtls", "anytls", "naive", "snell", "bridge":
		return Node{}, true, nil
	}
	if err := validateHostPort(ob.Server, ob.ServerPort); err != nil {
		return Node{}, false, err
	}
	n := Node{
		Name: firstNonEmpty(ob.Tag, ob.Server), Server: ob.Server, Port: ob.ServerPort,
		UUID: ob.UUID, Username: ob.Username, Password: ob.Password,
		Flow: ob.Flow, Network: ob.Network,
		TLS: sbTLSConvert(ob.TLS), Transport: sbTransportConvert(ob.Transport),
	}
	switch ob.Type {
	case "vless":
		n.Protocol = ProtoVLESS
		if err := validateUUID(ob.UUID); err != nil {
			return Node{}, false, err
		}
		n.SetExtra("packet_encoding", ob.PacketEncoding)
	case "vmess":
		n.Protocol = ProtoVMess
		n.Method = firstNonEmpty(ob.Security, "auto")
		if err := validateUUID(ob.UUID); err != nil {
			return Node{}, false, err
		}
		if ob.AlterID != 0 {
			n.SetExtra("alter_id", strconv.Itoa(ob.AlterID))
		}
		n.SetExtra("packet_encoding", ob.PacketEncoding)
	case "trojan":
		n.Protocol = ProtoTrojan
	case "shadowsocks":
		n.Protocol = ProtoShadowsocks
		n.Method = strings.ToLower(ob.Method)
		n.SetExtra("plugin", ob.Plugin)
		n.SetExtra("plugin_opts", ob.PluginOpts)
	case "hysteria2":
		n.Protocol = ProtoHysteria2
		if ob.Obfs != nil {
			n.SetExtra("obfs", ob.Obfs.Type)
			n.SetExtra("obfs_password", ob.Obfs.Password)
		}
		if ob.UpMbps != 0 {
			n.SetExtra("up_mbps", strconv.Itoa(ob.UpMbps))
		}
		if ob.DownMbps != 0 {
			n.SetExtra("down_mbps", strconv.Itoa(ob.DownMbps))
		}
	case "tuic":
		n.Protocol = ProtoTUIC
		if err := validateUUID(ob.UUID); err != nil {
			return Node{}, false, err
		}
		n.SetExtra("congestion_control", ob.CongestionControl)
		n.SetExtra("udp_relay_mode", ob.UDPRelayMode)
		if ob.UDPOverStream {
			n.SetExtra("udp_over_stream", "true")
		}
		if ob.ZeroRTT {
			n.SetExtra("zero_rtt", "true")
		}
		n.SetExtra("heartbeat", ob.Heartbeat)
	case "socks":
		n.Protocol = ProtoSOCKS
		n.SetExtra("version", firstNonEmpty(ob.Version, "5"))
	case "http":
		n.Protocol = ProtoHTTP
	case "wireguard": // legacy outbound form
		n.Protocol = ProtoWireGuard
		if err := validateWGKey(ob.PrivateKey); err != nil {
			return Node{}, false, errf("invalid_wg_key", "wireguard outbound private_key invalid")
		}
		if err := validateWGKey(ob.PeerPublic); err != nil {
			return Node{}, false, errf("invalid_wg_key", "wireguard outbound peer_public_key invalid")
		}
		n.WireGuard = &WGConfig{
			PrivateKey: ob.PrivateKey, Address: ob.LocalAddr, MTU: ob.MTU,
			Peers: []WGPeer{{
				PublicKey: ob.PeerPublic, PresharedKey: ob.PreShared,
				Endpoint:   fmt.Sprintf("%s:%d", ob.Server, ob.ServerPort),
				AllowedIPs: []string{"0.0.0.0/0", "::/0"},
				Reserved:   ob.Reserved,
			}},
		}
	default:
		return Node{}, false, errf("unsupported_singbox_type", "outbound type %q is not supported", ob.Type)
	}
	return n, false, nil
}

func sbEndpointToNode(ep sbEndpoint) (Node, error) {
	if err := validateWGKey(ep.PrivateKey); err != nil {
		return Node{}, errf("invalid_wg_key", "wireguard endpoint private_key invalid")
	}
	if len(ep.Peers) == 0 {
		return Node{}, errf("invalid_singbox_json", "wireguard endpoint without peers")
	}
	wg := &WGConfig{PrivateKey: ep.PrivateKey, Address: ep.Address, MTU: ep.MTU}
	for _, p := range ep.Peers {
		if err := validateWGKey(p.PublicKey); err != nil {
			return Node{}, errf("invalid_wg_key", "wireguard endpoint peer public_key invalid")
		}
		allowed := p.AllowedIPs
		if len(allowed) == 0 {
			allowed = []string{"0.0.0.0/0", "::/0"}
		}
		wg.Peers = append(wg.Peers, WGPeer{
			PublicKey: p.PublicKey, PresharedKey: p.PreSharedKey,
			Endpoint:            fmt.Sprintf("%s:%d", p.Address, p.Port),
			AllowedIPs:          allowed,
			PersistentKeepalive: p.PersistentKeepalive,
			Reserved:            p.Reserved,
		})
	}
	first := ep.Peers[0]
	return Node{
		Name: firstNonEmpty(ep.Tag, first.Address), Protocol: ProtoWireGuard,
		Server: first.Address, Port: first.Port, WireGuard: wg,
	}, nil
}
