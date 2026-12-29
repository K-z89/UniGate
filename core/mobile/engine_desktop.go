//go:build unigate_desktop

package mobile

import "github.com/Mrzinex/UniGate/core/bridge"

// RegisterEngine links a real engine (sing-box adapter) into the mobile API.
// Excluded from gomobile builds (interface types are not bindable); desktop
// c-shared builds use -tags unigate_desktop.
func RegisterEngine(engine bridge.Engine) {
	core.SetEngine(engine)
}

// Core exposes the underlying bridge for desktop entrypoints.
func Core() *bridge.Bridge { return core }
