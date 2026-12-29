package parser

import (
	"archive/zip"
	"bytes"
	"fmt"
	"io"
	"path"
	"strconv"
	"strings"
)

// ParseWireGuardConf parses a wg-quick style .conf (INI) text into a Node.
// name is used as the node name; empty falls back to the peer endpoint host.
func ParseWireGuardConf(text, name string) (Node, error) {
	wg := &WGConfig{}
	var peer *WGPeer
	section := ""
	flushPeer := func() {
		if peer != nil {
			wg.Peers = append(wg.Peers, *peer)
			peer = nil
		}
	}
	for _, line := range strings.Split(text, "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") || strings.HasPrefix(line, ";") {
			continue
		}
		if strings.HasPrefix(line, "[") && strings.HasSuffix(line, "]") {
			section = strings.ToLower(strings.TrimSpace(line[1 : len(line)-1]))
			if section == "peer" {
				flushPeer()
				peer = &WGPeer{}
			}
			continue
		}
		key, value, ok := strings.Cut(line, "=")
		if !ok {
			return Node{}, errf("invalid_wg_conf", "line without '=': %q", truncate(line, 48))
		}
		key = strings.ToLower(strings.TrimSpace(key))
		value = strings.TrimSpace(value)
		// Strip inline comments only when separated by whitespace, so base64
		// keys containing '#' or ';' (they cannot) stay intact.
		switch section {
		case "interface":
			switch key {
			case "privatekey":
				wg.PrivateKey = value
			case "address":
				wg.Address = append(wg.Address, splitCSV(value)...)
			case "dns":
				wg.DNS = append(wg.DNS, splitCSV(value)...)
			case "mtu":
				wg.MTU, _ = strconv.Atoi(value)
			case "listenport":
				wg.ListenPort, _ = strconv.Atoi(value)
			}
		case "peer":
			if peer == nil {
				peer = &WGPeer{}
			}
			switch key {
			case "publickey":
				peer.PublicKey = value
			case "presharedkey":
				peer.PresharedKey = value
			case "endpoint":
				peer.Endpoint = value
			case "allowedips":
				peer.AllowedIPs = append(peer.AllowedIPs, splitCSV(value)...)
			case "persistentkeepalive":
				peer.PersistentKeepalive, _ = strconv.Atoi(value)
			case "reserved":
				peer.Reserved = parseReserved(value)
			}
		default:
			return Node{}, errf("invalid_wg_conf", "key %q outside [Interface]/[Peer] section", key)
		}
	}
	flushPeer()

	if err := validateWGKey(wg.PrivateKey); err != nil {
		return Node{}, errf("invalid_wg_conf", "missing or invalid Interface PrivateKey")
	}
	if len(wg.Address) == 0 {
		return Node{}, errf("invalid_wg_conf", "missing Interface Address")
	}
	if len(wg.Peers) == 0 {
		return Node{}, errf("invalid_wg_conf", "no [Peer] section")
	}
	for i, p := range wg.Peers {
		if err := validateWGKey(p.PublicKey); err != nil {
			return Node{}, errf("invalid_wg_conf", "peer %d has missing or invalid PublicKey", i)
		}
		if p.PresharedKey != "" {
			if err := validateWGKey(p.PresharedKey); err != nil {
				return Node{}, errf("invalid_wg_conf", "peer %d has invalid PresharedKey", i)
			}
		}
		if len(p.AllowedIPs) == 0 {
			wg.Peers[i].AllowedIPs = []string{"0.0.0.0/0", "::/0"}
		}
	}
	host, port := "", 51820
	if ep := wg.Peers[0].Endpoint; ep != "" {
		h, p, err := splitHostPort(ep, 51820)
		if err != nil {
			return Node{}, err
		}
		host, port = h, p
	}
	if err := validateHostPort(host, port); err != nil {
		return Node{}, errf("invalid_wg_conf", "peer endpoint missing or invalid")
	}
	if name == "" {
		name = host
	}
	return Node{
		Name: name, Protocol: ProtoWireGuard, Server: host, Port: port,
		WireGuard: wg,
	}, nil
}

// Zip bundle limits. Bundles are parsed in memory only, never extracted.
const (
	MaxZipEntries      = 200
	MaxZipEntrySize    = 256 << 10 // 256 KiB per .conf
	MaxZipTotalSize    = 10 << 20  // 10 MiB total decompressed
	MaxZipRatio        = 100       // uncompressed/compressed cap per entry
	MaxZipArchiveSize  = 16 << 20  // 16 MiB compressed input cap
	zipRatioMinEntrySz = 4 << 10   // ratio check only above this size
)

// ParseWireGuardZip parses a .zip bundle of WireGuard .conf files with strict
// limits: entry count/size/total caps, compression-ratio cap (zip bombs),
// zip-slip path rejection, symlinks rejected, only .conf entries parsed.
func ParseWireGuardZip(data []byte) (Result, error) {
	if len(data) > MaxZipArchiveSize {
		return Result{}, errf("zip_too_large", "archive exceeds %d bytes", MaxZipArchiveSize)
	}
	r, err := zip.NewReader(bytes.NewReader(data), int64(len(data)))
	if err != nil {
		return Result{}, errf("invalid_zip", "not a valid zip archive")
	}
	if len(r.File) > MaxZipEntries {
		return Result{}, errf("zip_too_many_entries", "%d entries exceeds limit %d", len(r.File), MaxZipEntries)
	}
	res := Result{Kind: KindWireGuardZip}
	var total int64
	for _, f := range r.File {
		name := f.Name
		if f.FileInfo().IsDir() {
			continue
		}
		if err := checkZipEntryPath(name); err != nil {
			return Result{}, err
		}
		if f.Mode()&0o170000 == 0o120000 { // symlink
			return Result{}, errf("zip_symlink", "entry %q is a symlink", name)
		}
		if !strings.HasSuffix(strings.ToLower(name), ".conf") {
			res.Warnings = append(res.Warnings, fmt.Sprintf("skipped non-.conf entry %q", name))
			continue
		}
		if f.UncompressedSize64 > MaxZipEntrySize {
			return Result{}, errf("zip_entry_too_large", "entry %q exceeds %d bytes", name, MaxZipEntrySize)
		}
		if f.UncompressedSize64 > zipRatioMinEntrySz && f.CompressedSize64 > 0 &&
			f.UncompressedSize64/f.CompressedSize64 > MaxZipRatio {
			return Result{}, errf("zip_bomb", "entry %q compression ratio exceeds %d", name, MaxZipRatio)
		}
		total += int64(f.UncompressedSize64)
		if total > MaxZipTotalSize {
			return Result{}, errf("zip_too_large", "total decompressed size exceeds %d bytes", MaxZipTotalSize)
		}
		rc, err := f.Open()
		if err != nil {
			return Result{}, errf("invalid_zip", "cannot open entry %q", name)
		}
		content, err := io.ReadAll(io.LimitReader(rc, MaxZipEntrySize+1))
		rc.Close()
		if err != nil {
			return Result{}, errf("invalid_zip", "cannot read entry %q", name)
		}
		if len(content) > MaxZipEntrySize {
			return Result{}, errf("zip_entry_too_large", "entry %q exceeds %d bytes", name, MaxZipEntrySize)
		}
		nodeName := strings.TrimSuffix(path.Base(name), path.Ext(name))
		node, err := ParseWireGuardConf(string(content), nodeName)
		if err != nil {
			res.Warnings = append(res.Warnings, fmt.Sprintf("skipped %q: %v", name, err))
			continue
		}
		res.Nodes = append(res.Nodes, node)
	}
	if len(res.Nodes) == 0 {
		return Result{}, errf("zip_no_configs", "no valid WireGuard .conf entries in archive")
	}
	return res, nil
}

func checkZipEntryPath(name string) error {
	if name == "" || strings.HasPrefix(name, "/") || strings.HasPrefix(name, "\\") {
		return errf("zip_slip", "entry %q has an absolute path", name)
	}
	if len(name) >= 2 && name[1] == ':' { // windows drive
		return errf("zip_slip", "entry %q has an absolute path", name)
	}
	clean := path.Clean(strings.ReplaceAll(name, "\\", "/"))
	if clean == ".." || strings.HasPrefix(clean, "../") {
		return errf("zip_slip", "entry %q escapes the archive root", name)
	}
	return nil
}
