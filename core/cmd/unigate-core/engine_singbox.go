//go:build with_singbox && unigate_desktop

package main

import (
	singboxengine "github.com/Mrzinex/UniGate/core/engine/singbox"
	"github.com/Mrzinex/UniGate/core/mobile"
)

func init() {
	mobile.RegisterEngine(singboxengine.New())
}
