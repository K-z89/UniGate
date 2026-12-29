package warp

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestGenerateKeypair(t *testing.T) {
	priv, pub, err := GenerateKeypair()
	if err != nil {
		t.Fatal(err)
	}
	privBytes, err := base64.StdEncoding.DecodeString(priv)
	if err != nil || len(privBytes) != 32 {
		t.Fatalf("private key not 32-byte base64")
	}
	if privBytes[0]&7 != 0 || privBytes[31]&0x80 != 0 || privBytes[31]&0x40 == 0 {
		t.Fatal("private key not clamped")
	}
	pubBytes, err := base64.StdEncoding.DecodeString(pub)
	if err != nil || len(pubBytes) != 32 {
		t.Fatal("public key not 32-byte base64")
	}
	priv2, _, _ := GenerateKeypair()
	if priv == priv2 {
		t.Fatal("keypairs must be random")
	}
}

func mockCloudflare(t *testing.T) *httptest.Server {
	t.Helper()
	mux := http.NewServeMux()
	mux.HandleFunc("/reg", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			t.Errorf("method = %s", r.Method)
		}
		if r.Header.Get("CF-Client-Version") == "" {
			t.Error("missing CF-Client-Version")
		}
		var req registerRequest
		if err := json.NewDecoder(r.Body).Decode(&req); err != nil || req.Key == "" || req.TOS == "" {
			t.Errorf("bad register request: %+v err=%v", req, err)
		}
		peerPub := base64.StdEncoding.EncodeToString(make([]byte, 32))
		clientID := base64.StdEncoding.EncodeToString([]byte{9, 8, 7})
		fmt.Fprintf(w, `{
		  "id": "device-123", "token": "secret-token",
		  "account": {"account_type": "free", "warp_plus": false, "license": "free-license"},
		  "config": {
		    "client_id": %q,
		    "peers": [{"public_key": %q,
		               "endpoint": {"host": "engage.cloudflareclient.com:2408",
		                            "v4": "162.159.192.1:2408", "v6": "[2606:4700:d0::a29f:c001]:2408"}}],
		    "interface": {"addresses": {"v4": "172.16.0.2", "v6": "2606:4700:110:8a36::2"}}
		  }
		}`, clientID, peerPub)
	})
	mux.HandleFunc("/reg/device-123/account", func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPatch {
			t.Errorf("method = %s", r.Method)
		}
		if r.Header.Get("Authorization") != "Bearer secret-token" {
			t.Errorf("bad auth header")
		}
		var req map[string]string
		json.NewDecoder(r.Body).Decode(&req)
		if req["license"] != "WARP-PLUS-KEY" {
			t.Errorf("license not forwarded")
		}
		fmt.Fprint(w, `{"account_type":"plus","warp_plus":true,"license":"WARP-PLUS-KEY"}`)
	})
	return httptest.NewServer(mux)
}

func TestRegisterAndLicenseAgainstMock(t *testing.T) {
	srv := mockCloudflare(t)
	defer srv.Close()
	client := &Client{BaseURL: srv.URL}
	account, err := client.Register(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if account.ID != "device-123" || account.Endpoint != "engage.cloudflareclient.com:2408" ||
		len(account.Addresses) != 2 || account.Addresses[0] != "172.16.0.2/32" ||
		len(account.Reserved) != 3 || account.Reserved[0] != 9 {
		t.Fatalf("account: %+v", account)
	}
	if err := client.ApplyLicense(context.Background(), account, "WARP-PLUS-KEY"); err != nil {
		t.Fatal(err)
	}
	if !account.WarpPlus || account.AccountType != "plus" {
		t.Fatalf("license not applied: %+v", account)
	}
}

func TestSaveLoadPermissions(t *testing.T) {
	srv := mockCloudflare(t)
	defer srv.Close()
	account, err := (&Client{BaseURL: srv.URL}).Register(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(t.TempDir(), "sub", "warp.json")
	if err := Save(account, path); err != nil {
		t.Fatal(err)
	}
	info, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if info.Mode().Perm() != 0o600 {
		t.Fatalf("perms = %o, want 600", info.Mode().Perm())
	}
	loaded, err := Load(path)
	if err != nil || loaded.ID != account.ID || loaded.PrivateKey != account.PrivateKey {
		t.Fatalf("load: %+v err=%v", loaded, err)
	}
	if strings.Contains(fmt.Sprintf("%v", err), account.PrivateKey) {
		t.Fatal("secret leaked into error")
	}
}

func TestRegisterHTTPError(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "nope", http.StatusTooManyRequests)
	}))
	defer srv.Close()
	_, err := (&Client{BaseURL: srv.URL}).Register(context.Background())
	if err == nil {
		t.Fatal("expected error")
	}
	if we, ok := err.(*Error); !ok || we.Code != "warp_register_failed" {
		t.Fatalf("wrong error %v", err)
	}
}
