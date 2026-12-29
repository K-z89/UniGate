# parser

Universal auto-detect importer. `Parse(raw)` classifies subscription URLs,
single URIs (vless/vmess/trojan/ss/hysteria2/tuic/socks/http/wg), URI lists,
base64 blobs, WireGuard `.conf`, Clash YAML and sing-box JSON; `ParseBytes`
adds hardened `.zip` bundles (entry/size/ratio caps, zip-slip rejection,
in-memory only). `tg://proxy` links land in `Result.MTProto`, separate from
traffic nodes. `FetchSubscription` parses subscription-userinfo /
profile-title (incl. `base64:`) / profile-update-interval / support-url /
profile-web-page-url headers. A bare http(s) URL is a subscription; an
http(s) URI with userinfo is an HTTP proxy node.
