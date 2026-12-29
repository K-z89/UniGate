//go:build unigate_cshared

package main

/*
#include <stdlib.h>
*/
import "C"

import (
	"unsafe"

	"github.com/Mrzinex/UniGate/core/mobile"
)

// FFI surface for desktop (Windows DLL / Linux .so / macOS .dylib):
//
//	go build -buildmode=c-shared -tags "unigate_cshared unigate_desktop with_singbox with_quic with_wireguard with_utls" -o libunigate.so ./cmd/unigate-core
//
// Every UniGate* function returns a heap-allocated C string containing the
// JSON envelope documented in package mobile; the caller must release it
// with UniGateFree.

func goString(s *C.char) string {
	if s == nil {
		return ""
	}
	return C.GoString(s)
}

//export UniGateVersion
func UniGateVersion() *C.char { return C.CString(mobile.Version()) }

//export UniGateStart
func UniGateStart(payload *C.char) *C.char {
	return C.CString(mobile.Start(goString(payload)))
}

//export UniGateStop
func UniGateStop() *C.char { return C.CString(mobile.Stop()) }

//export UniGateSwitchNode
func UniGateSwitchNode(tag *C.char) *C.char {
	return C.CString(mobile.SwitchNode(goString(tag)))
}

//export UniGateReload
func UniGateReload() *C.char { return C.CString(mobile.Reload()) }

//export UniGateStatusJSON
func UniGateStatusJSON() *C.char { return C.CString(mobile.StatusJSON()) }

//export UniGateStatsJSON
func UniGateStatsJSON() *C.char { return C.CString(mobile.StatsJSON()) }

//export UniGateProbeJSON
func UniGateProbeJSON(payload *C.char) *C.char {
	return C.CString(mobile.ProbeJSON(goString(payload)))
}

//export UniGateParseImportJSON
func UniGateParseImportJSON(raw *C.char) *C.char {
	return C.CString(mobile.ParseImportJSON(goString(raw)))
}

//export UniGateBuildConfigJSON
func UniGateBuildConfigJSON(settings *C.char) *C.char {
	return C.CString(mobile.BuildConfigJSON(goString(settings)))
}

//export UniGateRegisterWarpJSON
func UniGateRegisterWarpJSON(accountPath *C.char) *C.char {
	return C.CString(mobile.RegisterWarpJSON(goString(accountPath)))
}

//export UniGateImportWarpLicenseJSON
func UniGateImportWarpLicenseJSON(accountPath, licenseKey *C.char) *C.char {
	return C.CString(mobile.ImportWarpLicenseJSON(goString(accountPath), goString(licenseKey)))
}

//export UniGateFree
func UniGateFree(p *C.char) { C.free(unsafe.Pointer(p)) }
