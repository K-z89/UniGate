//go:build with_singbox && !unigate_desktop

package mobile

import singboxengine "github.com/Mrzinex/UniGate/core/engine/singbox"

func init() {
	core.SetEngine(singboxengine.New())
}
