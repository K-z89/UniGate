# warp

Free Cloudflare WARP registration (`POST api.cloudflareclient.com/v0a2158/reg`,
X25519 keypair via stdlib `crypto/ecdh`, reserved bytes from `client_id`) and
WARP+ license import (`PATCH /reg/{id}/account`). Account JSON persists
atomically with `0600` perms. Keys/tokens are never logged. Tests use an
httptest mock; no live registration in tests.
