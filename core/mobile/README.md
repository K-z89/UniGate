# mobile

gomobile-friendly API: string-in/string-out JSON envelopes
(`{"ok":bool,"data":...}` / `{"ok":false,"error":{"code","message"}}`).
Start/Stop/SwitchNode/Reload/StatusJSON/StatsJSON/ProbeJSON/
ParseImportJSON/BuildConfigJSON/RegisterWarpJSON/ImportWarpLicenseJSON.
`RegisterEngine` (desktop only, tag `unigate_desktop`) links the sing-box
adapter; gomobile builds bind this package with the sing-box tags.
