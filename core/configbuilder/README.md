# configbuilder

Compiles `Settings` (nodes, manual/Auto-Pilot urltest, routing rule-sets:
bypass-Iran geosite/geoip, bypass-private, AdBlock, custom direct/proxy/block
domain+IP rules; WARP chain all-traffic or smart-domain; Gaming Mode;
split-tunnel packages/processes; TUN) into validated sing-box JSON.

WireGuard (nodes and WARP) is emitted as a sing-box **endpoint** with
`detour` support — the legacy outbound form was removed in sing-box 1.13.
Warnings are structured (`warp_udp_unsupported`, `transport_unsupported`,
`gaming_jitter_lock`). Gaming "Jitter-Lock" is a urltest group with large
tolerance (1500ms) and hysteria2-first ordering, MTU 1280, WG keepalive 10.
