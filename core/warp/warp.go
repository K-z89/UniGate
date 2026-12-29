// Package warp registers free Cloudflare WARP accounts and imports WARP+
// license keys. Keys and tokens are secrets: they are never logged and are
// persisted with 0600 permissions only.
package warp

import (
	"bytes"
	"context"
	"crypto/ecdh"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// DefaultBaseURL is the Cloudflare client API base used for registration.
const DefaultBaseURL = "https://api.cloudflareclient.com/v0a2158"

// clientVersion mimics the official Android client; the API rejects
// requests without a plausible CF-Client-Version.
const clientVersion = "a-6.33-2158"
const userAgent = "okhttp/3.12.1"

// Account is a registered WARP account with everything needed to build a
// WireGuard endpoint. Persisted as JSON (0600).
type Account struct {
	ID           string   `json:"id"`
	Token        string   `json:"token"`
	PrivateKey   string   `json:"private_key"`
	PublicKey    string   `json:"public_key"`
	PeerPublic   string   `json:"peer_public_key"`
	Endpoint     string   `json:"endpoint"` // host:port
	Addresses    []string `json:"addresses"`
	Reserved     []int    `json:"reserved,omitempty"`
	AccountType  string   `json:"account_type,omitempty"` // free|plus|...
	WarpPlus     bool     `json:"warp_plus,omitempty"`
	License      string   `json:"license,omitempty"`
	RegisteredAt string   `json:"registered_at,omitempty"`
}

// Error is a structured warp error.
type Error struct {
	Code    string `json:"code"`
	Message string `json:"message"`
}

func (e *Error) Error() string { return e.Code + ": " + e.Message }

func errf(code, format string, args ...any) *Error {
	return &Error{Code: code, Message: fmt.Sprintf(format, args...)}
}

// Client talks to the Cloudflare client API. BaseURL/HTTPClient are
// injectable for tests.
type Client struct {
	BaseURL    string
	HTTPClient *http.Client
}

func (c *Client) baseURL() string {
	if c != nil && c.BaseURL != "" {
		return strings.TrimSuffix(c.BaseURL, "/")
	}
	return DefaultBaseURL
}

func (c *Client) httpClient() *http.Client {
	if c != nil && c.HTTPClient != nil {
		return c.HTTPClient
	}
	return &http.Client{Timeout: 30 * time.Second}
}

// GenerateKeypair creates a WireGuard (X25519, clamped) keypair, base64.
func GenerateKeypair() (privateKey, publicKey string, err error) {
	raw := make([]byte, 32)
	if _, err := rand.Read(raw); err != nil {
		return "", "", errf("keygen_failed", "entropy failure")
	}
	// WireGuard clamping.
	raw[0] &= 248
	raw[31] = (raw[31] & 127) | 64
	priv, err := ecdh.X25519().NewPrivateKey(raw)
	if err != nil {
		return "", "", errf("keygen_failed", "invalid X25519 private key")
	}
	return base64.StdEncoding.EncodeToString(raw),
		base64.StdEncoding.EncodeToString(priv.PublicKey().Bytes()), nil
}

type registerRequest struct {
	Key          string `json:"key"`
	InstallID    string `json:"install_id"`
	FCMToken     string `json:"fcm_token"`
	TOS          string `json:"tos"`
	Model        string `json:"model"`
	SerialNumber string `json:"serial_number"`
	Locale       string `json:"locale"`
}

type registerResponse struct {
	ID      string `json:"id"`
	Token   string `json:"token"`
	Account struct {
		AccountType string `json:"account_type"`
		WarpPlus    bool   `json:"warp_plus"`
		License     string `json:"license"`
	} `json:"account"`
	Config struct {
		ClientID string `json:"client_id"`
		Peers    []struct {
			PublicKey string `json:"public_key"`
			Endpoint  struct {
				Host string `json:"host"`
				V4   string `json:"v4"`
				V6   string `json:"v6"`
			} `json:"endpoint"`
		} `json:"peers"`
		Interface struct {
			Addresses struct {
				V4 string `json:"v4"`
				V6 string `json:"v6"`
			} `json:"addresses"`
		} `json:"interface"`
	} `json:"config"`
}

// Register creates a new free WARP account. It performs a real network call
// to Cloudflare; tests inject an httptest server via Client.BaseURL.
func (c *Client) Register(ctx context.Context) (*Account, error) {
	privateKey, publicKey, err := GenerateKeypair()
	if err != nil {
		return nil, err
	}
	body, _ := json.Marshal(registerRequest{
		Key:    publicKey,
		TOS:    time.Now().UTC().Format(time.RFC3339),
		Model:  "UniGate",
		Locale: "en_US",
	})
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, c.baseURL()+"/reg", bytes.NewReader(body))
	if err != nil {
		return nil, errf("warp_register_failed", "building request: %v", err)
	}
	c.setHeaders(req, "")
	resp, err := c.httpClient().Do(req)
	if err != nil {
		return nil, errf("warp_register_failed", "request failed: %v", err)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return nil, errf("warp_register_failed", "reading response: %v", err)
	}
	if resp.StatusCode != http.StatusOK && resp.StatusCode != http.StatusCreated {
		return nil, errf("warp_register_failed", "Cloudflare returned HTTP %d", resp.StatusCode)
	}
	var reg registerResponse
	if err := json.Unmarshal(data, &reg); err != nil {
		return nil, errf("warp_register_failed", "unparseable registration response")
	}
	account, err := accountFromResponse(reg, privateKey, publicKey)
	if err != nil {
		return nil, err
	}
	account.RegisteredAt = time.Now().UTC().Format(time.RFC3339)
	return account, nil
}

func accountFromResponse(reg registerResponse, privateKey, publicKey string) (*Account, error) {
	if reg.ID == "" || reg.Token == "" {
		return nil, errf("warp_register_failed", "response missing account id/token")
	}
	if len(reg.Config.Peers) == 0 || reg.Config.Peers[0].PublicKey == "" {
		return nil, errf("warp_register_failed", "response missing peer config")
	}
	peer := reg.Config.Peers[0]
	endpoint := peer.Endpoint.Host
	if endpoint == "" {
		endpoint = peer.Endpoint.V4
	}
	if endpoint == "" {
		endpoint = "engage.cloudflareclient.com:2408"
	}
	account := &Account{
		ID:          reg.ID,
		Token:       reg.Token,
		PrivateKey:  privateKey,
		PublicKey:   publicKey,
		PeerPublic:  peer.PublicKey,
		Endpoint:    endpoint,
		AccountType: reg.Account.AccountType,
		WarpPlus:    reg.Account.WarpPlus,
		License:     reg.Account.License,
	}
	if v4 := reg.Config.Interface.Addresses.V4; v4 != "" {
		account.Addresses = append(account.Addresses, withPrefix(v4, "/32"))
	}
	if v6 := reg.Config.Interface.Addresses.V6; v6 != "" {
		account.Addresses = append(account.Addresses, withPrefix(v6, "/128"))
	}
	if len(account.Addresses) == 0 {
		return nil, errf("warp_register_failed", "response missing interface addresses")
	}
	if reg.Config.ClientID != "" {
		if decoded, err := base64.StdEncoding.DecodeString(reg.Config.ClientID); err == nil && len(decoded) == 3 {
			account.Reserved = []int{int(decoded[0]), int(decoded[1]), int(decoded[2])}
		}
	}
	return account, nil
}

func withPrefix(addr, prefix string) string {
	if strings.Contains(addr, "/") {
		return addr
	}
	return addr + prefix
}

func (c *Client) setHeaders(req *http.Request, token string) {
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("User-Agent", userAgent)
	req.Header.Set("CF-Client-Version", clientVersion)
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
}

// ApplyLicense upgrades the account with a WARP+ license key via
// PATCH /reg/{id}/account. The license key is a secret; never logged.
func (c *Client) ApplyLicense(ctx context.Context, account *Account, licenseKey string) error {
	if account == nil || account.ID == "" || account.Token == "" {
		return errf("warp_no_account", "register a WARP account before importing a license")
	}
	licenseKey = strings.TrimSpace(licenseKey)
	if licenseKey == "" {
		return errf("warp_invalid_license", "license key is empty")
	}
	body, _ := json.Marshal(map[string]string{"license": licenseKey})
	url := fmt.Sprintf("%s/reg/%s/account", c.baseURL(), account.ID)
	req, err := http.NewRequestWithContext(ctx, http.MethodPatch, url, bytes.NewReader(body))
	if err != nil {
		return errf("warp_license_failed", "building request: %v", err)
	}
	c.setHeaders(req, account.Token)
	resp, err := c.httpClient().Do(req)
	if err != nil {
		return errf("warp_license_failed", "request failed: %v", err)
	}
	defer resp.Body.Close()
	data, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if resp.StatusCode != http.StatusOK {
		return errf("warp_license_failed", "Cloudflare returned HTTP %d", resp.StatusCode)
	}
	var updated struct {
		AccountType string `json:"account_type"`
		WarpPlus    bool   `json:"warp_plus"`
		License     string `json:"license"`
	}
	if err := json.Unmarshal(data, &updated); err == nil {
		if updated.AccountType != "" {
			account.AccountType = updated.AccountType
		}
		account.WarpPlus = updated.WarpPlus || updated.AccountType == "plus" ||
			updated.AccountType == "unlimited"
		if updated.License != "" {
			account.License = updated.License
		}
	}
	return nil
}

// Save persists the account JSON to path with 0600 permissions (parent
// directory created 0700). The write is atomic via a temp file + rename.
func Save(account *Account, path string) error {
	if account == nil {
		return errf("warp_no_account", "nothing to save")
	}
	dir := filepath.Dir(path)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return errf("warp_save_failed", "creating directory: %v", err)
	}
	data, err := json.MarshalIndent(account, "", "  ")
	if err != nil {
		return errf("warp_save_failed", "encoding account")
	}
	tmp, err := os.CreateTemp(dir, ".warp-*.tmp")
	if err != nil {
		return errf("warp_save_failed", "creating temp file: %v", err)
	}
	tmpName := tmp.Name()
	defer os.Remove(tmpName)
	if err := tmp.Chmod(0o600); err != nil {
		tmp.Close()
		return errf("warp_save_failed", "setting permissions: %v", err)
	}
	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		return errf("warp_save_failed", "writing account: %v", err)
	}
	if err := tmp.Close(); err != nil {
		return errf("warp_save_failed", "closing account file: %v", err)
	}
	if err := os.Rename(tmpName, path); err != nil {
		return errf("warp_save_failed", "renaming account file: %v", err)
	}
	return os.Chmod(path, 0o600)
}

// Load reads a previously saved account.
func Load(path string) (*Account, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, errf("warp_load_failed", "reading account: %v", err)
	}
	var account Account
	if err := json.Unmarshal(data, &account); err != nil {
		return nil, errf("warp_load_failed", "account file is corrupt")
	}
	if account.PrivateKey == "" || account.PeerPublic == "" {
		return nil, errf("warp_load_failed", "account file missing keys")
	}
	return &account, nil
}
