package configbuilder

import (
	"encoding/json"
	"fmt"
	"net"
	"strconv"
	"strings"

	"github.com/Mrzinex/UniGate/core/parser"
)

// NodeOutbound converts one Node into a sing-box outbound object, or an
// endpoint object for WireGuard (isEndpoint=true). Exported for the sing-box
// engine adapter's ephemeral URLTest probing.
func NodeOutbound(n parser.Node, tag string, gaming bool) (obj map[string]any, isEndpoint bool, warnings []Warning, err error) {
	if n.Protocol == parser.ProtoWireGuard {
		ep, err := wireGuardEndpoint(n, tag, gaming)
		return ep, true, nil, err
	}
	obj = map[string]any{
		"tag": tag, "server": n.Server, "server_port": n.Port,
	}
	switch n.Protocol {
	case parser.ProtoVLESS:
		obj["type"] = "vless"
		obj["uuid"] = n.UUID
		if n.Flow != "" {
			obj["flow"] = n.Flow
		}
		enc := n.Extra["packet_encoding"]
		if enc == "" && n.Flow == "xtls-rprx-vision" {
			enc = "xudp" // vision flow carries UDP via XUDP packet encoding
		}
		if enc != "" && enc != "none" {
			obj["packet_encoding"] = enc
		}
	case parser.ProtoVMess:
		obj["type"] = "vmess"
		obj["uuid"] = n.UUID
		obj["security"] = firstNonEmpty(n.Method, "auto")
		if aid, convErr := strconv.Atoi(n.Extra["alter_id"]); convErr == nil && aid != 0 {
			obj["alter_id"] = aid
		}
		if enc := n.Extra["packet_encoding"]; enc != "" && enc != "none" {
			obj["packet_encoding"] = enc
		}
	case parser.ProtoTrojan:
		obj["type"] = "trojan"
		obj["password"] = n.Password
	case parser.ProtoShadowsocks:
		obj["type"] = "shadowsocks"
		obj["method"] = n.Method
		obj["password"] = n.Password
		if plugin := n.Extra["plugin"]; plugin != "" {
			if plugin == "obfs" {
				plugin = "obfs-local"
			}
			obj["plugin"] = plugin
			if opts := n.Extra["plugin_opts"]; opts != "" {
				obj["plugin_opts"] = opts
			}
		}
		if n.Network != "" {
			obj["network"] = n.Network
		}
	case parser.ProtoHysteria2:
		obj["type"] = "hysteria2"
		obj["password"] = n.Password
		if obfs := n.Extra["obfs"]; obfs != "" {
			obj["obfs"] = map[string]any{
				"type": obfs, "password": n.Extra["obfs_password"],
			}
		}
		if up, convErr := strconv.Atoi(n.Extra["up_mbps"]); convErr == nil && up > 0 {
			obj["up_mbps"] = up
		}
		if down, convErr := strconv.Atoi(n.Extra["down_mbps"]); convErr == nil && down > 0 {
			obj["down_mbps"] = down
		}
		if ports := n.Extra["server_ports"]; ports != "" {
			obj["server_ports"] = []string{strings.ReplaceAll(ports, "-", ":")}
		}
	case parser.ProtoTUIC:
		obj["type"] = "tuic"
		obj["uuid"] = n.UUID
		obj["password"] = n.Password
		if cc := n.Extra["congestion_control"]; cc != "" {
			obj["congestion_control"] = cc
		}
		if mode := n.Extra["udp_relay_mode"]; mode != "" {
			obj["udp_relay_mode"] = mode
		}
		if n.Extra["udp_over_stream"] == "true" {
			obj["udp_over_stream"] = true
		}
		if n.Extra["zero_rtt"] == "true" {
			obj["zero_rtt_handshake"] = true
		}
		if hb := n.Extra["heartbeat"]; hb != "" {
			obj["heartbeat"] = hb
		}
	case parser.ProtoSOCKS:
		obj["type"] = "socks"
		obj["version"] = firstNonEmpty(n.Extra["version"], "5")
		if n.Username != "" {
			obj["username"] = n.Username
			obj["password"] = n.Password
		}
		if n.Extra["udp"] == "false" {
			obj["network"] = "tcp"
		}
	case parser.ProtoHTTP:
		obj["type"] = "http"
		if n.Username != "" {
			obj["username"] = n.Username
			obj["password"] = n.Password
		}
	default:
		return nil, false, nil, errf("unsupported_protocol",
			"protocol %q cannot be built into a sing-box outbound", n.Protocol)
	}

	if tls := tlsObject(n); tls != nil {
		obj["tls"] = tls
	}
	if transport, warn := transportObject(n); transport != nil {
		obj["transport"] = transport
	} else if warn != nil {
		warnings = append(warnings, *warn)
	}
	return obj, false, warnings, nil
}

func firstNonEmpty(vals ...string) string {
	for _, v := range vals {
		if v != "" {
			return v
		}
	}
	return ""
}

func tlsObject(n parser.Node) map[string]any {
	needsTLS := n.Protocol == parser.ProtoTrojan ||
		n.Protocol == parser.ProtoHysteria2 || n.Protocol == parser.ProtoTUIC
	if n.TLS == nil && !needsTLS {
		return nil
	}
	tls := map[string]any{"enabled": true}
	serverName := n.Server
	var alpn []string
	insecure := false
	fingerprint := ""
	var reality *parser.Reality
	if n.TLS != nil {
		if n.TLS.ServerName != "" {
			serverName = n.TLS.ServerName
		}
		alpn = n.TLS.ALPN
		insecure = n.TLS.Insecure
		fingerprint = n.TLS.Fingerprint
		reality = n.TLS.Reality
	}
	if n.Protocol == parser.ProtoTUIC && len(alpn) == 0 {
		alpn = []string{"h3"}
	}
	tls["server_name"] = serverName
	if len(alpn) > 0 {
		tls["alpn"] = alpn
	}
	if insecure {
		tls["insecure"] = true
	}
	if fingerprint != "" {
		tls["utls"] = map[string]any{"enabled": true, "fingerprint": fingerprint}
	}
	if reality != nil && reality.Enabled {
		r := map[string]any{"enabled": true, "public_key": reality.PublicKey}
		if reality.ShortID != "" {
			r["short_id"] = reality.ShortID
		}
		tls["reality"] = r
		if fingerprint == "" {
			// REALITY requires uTLS in sing-box.
			tls["utls"] = map[string]any{"enabled": true, "fingerprint": "chrome"}
		}
	}
	return tls
}

func transportObject(n parser.Node) (map[string]any, *Warning) {
	if n.Transport == nil {
		return nil, nil
	}
	switch n.Transport.Type {
	case "", "tcp":
		return nil, nil
	case "ws":
		obj := map[string]any{"type": "ws", "path": firstNonEmpty(n.Transport.Path, "/")}
		headers := map[string]any{}
		for k, v := range n.Transport.Headers {
			headers[k] = v
		}
		if n.Transport.Host != "" {
			headers["Host"] = n.Transport.Host
		}
		if len(headers) > 0 {
			obj["headers"] = headers
		}
		return obj, nil
	case "grpc":
		return map[string]any{
			"type": "grpc", "service_name": n.Transport.ServiceName,
		}, nil
	case "http":
		obj := map[string]any{"type": "http", "path": firstNonEmpty(n.Transport.Path, "/")}
		if n.Transport.Host != "" {
			obj["host"] = []string{n.Transport.Host}
		}
		return obj, nil
	case "httpupgrade":
		obj := map[string]any{"type": "httpupgrade", "path": firstNonEmpty(n.Transport.Path, "/")}
		if n.Transport.Host != "" {
			obj["host"] = n.Transport.Host
		}
		return obj, nil
	case "quic":
		return map[string]any{"type": "quic"}, nil
	case "xhttp":
		// sing-box has no XHTTP transport (Xray-only). Generate the config
		// without it but flag loudly: the node will likely not connect.
		return nil, &Warning{
			Code: WarnTransportUnsupported,
			Message: fmt.Sprintf("node %q uses xhttp transport, which sing-box does not support; "+
				"config generated without transport and will likely fail to connect", n.Name),
		}
	default:
		return nil, &Warning{
			Code:    WarnTransportUnsupported,
			Message: fmt.Sprintf("node %q uses unknown transport %q; generated without transport", n.Name, n.Transport.Type),
		}
	}
}

func wireGuardEndpoint(n parser.Node, tag string, gaming bool) (map[string]any, error) {
	if n.WireGuard == nil || n.WireGuard.PrivateKey == "" || len(n.WireGuard.Peers) == 0 {
		return nil, errf("invalid_wireguard_node", "node %q has no WireGuard config", n.Name)
	}
	wg := n.WireGuard
	mtu := wg.MTU
	if gaming {
		mtu = 1280
	} else if mtu == 0 {
		mtu = 1408
	}
	var peers []any
	for _, p := range wg.Peers {
		host, portStr, err := net.SplitHostPort(p.Endpoint)
		if err != nil {
			return nil, errf("invalid_wireguard_node", "peer endpoint %q is not host:port", p.Endpoint)
		}
		port, _ := strconv.Atoi(portStr)
		peer := map[string]any{
			"address": host, "port": port, "public_key": p.PublicKey,
			"allowed_ips": firstNonEmptySlice(p.AllowedIPs, []string{"0.0.0.0/0", "::/0"}),
		}
		if p.PresharedKey != "" {
			peer["pre_shared_key"] = p.PresharedKey
		}
		keepalive := p.PersistentKeepalive
		if gaming {
			keepalive = 10
		}
		if keepalive > 0 {
			peer["persistent_keepalive_interval"] = keepalive
		}
		if len(p.Reserved) == 3 {
			peer["reserved"] = p.Reserved
		}
		peers = append(peers, peer)
	}
	return map[string]any{
		"type": "wireguard", "tag": tag, "mtu": mtu,
		"address": wg.Address, "private_key": wg.PrivateKey, "peers": peers,
	}, nil
}

func firstNonEmptySlice(v, fallback []string) []string {
	if len(v) > 0 {
		return v
	}
	return fallback
}

// Validate structurally validates a sing-box JSON config: required sections,
// unique tags across outbounds+endpoints, and that every detour / group
// member / route target / rule-set reference resolves. It does not replace
// sing-box's own option parsing (see engine/singbox ValidateConfig).
func Validate(configJSON []byte) error {
	var cfg map[string]any
	if err := json.Unmarshal(configJSON, &cfg); err != nil {
		return errf("invalid_config_json", "config is not valid JSON: %v", err)
	}
	outbounds, _ := cfg["outbounds"].([]any)
	if len(outbounds) == 0 {
		return errf("invalid_config", "config has no outbounds")
	}
	tags := map[string]bool{}
	collect := func(list []any, section string) error {
		for _, item := range list {
			obj, ok := item.(map[string]any)
			if !ok {
				return errf("invalid_config", "%s entry is not an object", section)
			}
			typ, _ := obj["type"].(string)
			tag, _ := obj["tag"].(string)
			if typ == "" || tag == "" {
				return errf("invalid_config", "%s entry missing type/tag", section)
			}
			if tags[tag] {
				return errf("invalid_config", "duplicate tag %q", tag)
			}
			tags[tag] = true
		}
		return nil
	}
	endpoints, _ := cfg["endpoints"].([]any)
	if err := collect(outbounds, "outbounds"); err != nil {
		return err
	}
	if err := collect(endpoints, "endpoints"); err != nil {
		return err
	}

	checkRef := func(ref, what string) error {
		if ref != "" && !tags[ref] {
			return errf("invalid_config", "%s references unknown tag %q", what, ref)
		}
		return nil
	}
	for _, list := range [][]any{outbounds, endpoints} {
		for _, item := range list {
			obj := item.(map[string]any)
			tag, _ := obj["tag"].(string)
			if detour, _ := obj["detour"].(string); detour != "" {
				if err := checkRef(detour, "detour of "+tag); err != nil {
					return err
				}
			}
			if members, ok := obj["outbounds"].([]any); ok {
				if len(members) == 0 {
					return errf("invalid_config", "group %q has no members", tag)
				}
				for _, m := range members {
					if err := checkRef(fmt.Sprint(m), "group "+tag); err != nil {
						return err
					}
				}
			}
			if def, _ := obj["default"].(string); def != "" {
				if err := checkRef(def, "default of "+tag); err != nil {
					return err
				}
			}
		}
	}

	route, _ := cfg["route"].(map[string]any)
	if route == nil {
		return errf("invalid_config", "config has no route section")
	}
	if final, _ := route["final"].(string); final != "" {
		if err := checkRef(final, "route.final"); err != nil {
			return err
		}
	}
	ruleSetTags := map[string]bool{}
	if sets, ok := route["rule_set"].([]any); ok {
		for _, item := range sets {
			if obj, ok := item.(map[string]any); ok {
				if tag, _ := obj["tag"].(string); tag != "" {
					ruleSetTags[tag] = true
				}
			}
		}
	}
	checkRules := func(rules []any, what string) error {
		for _, item := range rules {
			rule, ok := item.(map[string]any)
			if !ok {
				continue
			}
			if outbound, _ := rule["outbound"].(string); outbound != "" {
				if err := checkRef(outbound, what+" rule"); err != nil {
					return err
				}
			}
			if sets, ok := rule["rule_set"].([]any); ok {
				for _, s := range sets {
					if !ruleSetTags[fmt.Sprint(s)] {
						return errf("invalid_config", "%s rule references unknown rule_set %q", what, s)
					}
				}
			}
		}
		return nil
	}
	if rules, ok := route["rules"].([]any); ok {
		if err := checkRules(rules, "route"); err != nil {
			return err
		}
	}
	if dns, ok := cfg["dns"].(map[string]any); ok {
		servers, _ := dns["servers"].([]any)
		if len(servers) == 0 {
			return errf("invalid_config", "dns section has no servers")
		}
		dnsTags := map[string]bool{}
		for _, item := range servers {
			if obj, ok := item.(map[string]any); ok {
				if tag, _ := obj["tag"].(string); tag != "" {
					dnsTags[tag] = true
				}
				if detour, _ := obj["detour"].(string); detour != "" {
					if err := checkRef(detour, "dns server detour"); err != nil {
						return err
					}
				}
			}
		}
		if final, _ := dns["final"].(string); final != "" && !dnsTags[final] {
			return errf("invalid_config", "dns.final references unknown server %q", final)
		}
		if rules, ok := dns["rules"].([]any); ok {
			for _, item := range rules {
				if rule, ok := item.(map[string]any); ok {
					if sets, ok := rule["rule_set"].([]any); ok {
						for _, s := range sets {
							if !ruleSetTags[fmt.Sprint(s)] {
								return errf("invalid_config", "dns rule references unknown rule_set %q", s)
							}
						}
					}
				}
			}
		}
	}
	return nil
}
