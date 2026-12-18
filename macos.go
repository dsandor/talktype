package main

/*
#cgo CFLAGS: -mmacosx-version-min=11.0 -Wno-deprecated-declarations
#cgo LDFLAGS: -framework Cocoa -framework AVFoundation -framework ApplicationServices
#include <stdlib.h>
#include "bridge.h"
*/
import "C"

import (
	"log"
	"math"
	"unsafe"
)

type status int

const (
	stIdle      status = C.TT_IDLE
	stRecording status = C.TT_RECORDING
	stBusy      status = C.TT_BUSY
	stLocked    status = C.TT_LOCKED
	stError     status = C.TT_ERROR
)

// Events coming from the hotkey tap (on the main thread) into the controller.
var hotkeyEvents = make(chan hkEvent, 32)

// appRef is set once the App is constructed so menu callbacks can reach config.
var appRef *App

type hkEvent int

const (
	hkDown hkEvent = iota
	hkUp
	hkOther
)

func send(e hkEvent) {
	select {
	case hotkeyEvents <- e:
	default: // never block the main run loop
	}
}

//export goHotkey
func goHotkey(down C.int) {
	if down != 0 {
		send(hkDown)
	} else {
		send(hkUp)
	}
}

//export goOtherKey
func goOtherKey() { send(hkOther) }

//export goOpenSettings
func goOpenSettings() {
	if appRef == nil {
		return
	}
	cfg := appRef.conf()
	chk, cout, cmodel := C.CString(cfg.Hotkey), C.CString(cfg.Output), C.CString(currentModelID(cfg))
	defer C.free(unsafe.Pointer(chk))
	defer C.free(unsafe.Pointer(cout))
	defer C.free(unsafe.Pointer(cmodel))
	C.tt_settings_show(chk, cout, cmodel, C.int(cfg.Threads), cbool(cfg.Sounds), cbool(cfg.TrailingSpace), cbool(cfg.Overlay))
}

// goAudioLevel feeds the overlay's level meter (called ~30x a second while listening).
//
//export goAudioLevel
func goAudioLevel() C.float {
	return C.float(math.Float32frombits(audioLevel.Load()))
}

//export goApplySettings
func goApplySettings(hotkey, output, model *C.char, threads, sounds, trailing, overlay C.int) {
	if appRef == nil {
		return
	}
	s := uiSettings{
		Hotkey:   C.GoString(hotkey),
		Output:   C.GoString(output),
		Model:    C.GoString(model),
		Threads:  int(threads),
		Sounds:   sounds != 0,
		Trailing: trailing != 0,
		Overlay:  overlay != 0,
	}
	if err := appRef.applySettings(s); err != nil {
		log.Printf("settings: %v", err)
		setStatus(stError, "Settings: "+err.Error())
		return
	}
	log.Printf("settings saved — hotkey=%s output=%s model=%s threads=%d", s.Hotkey, s.Output, s.Model, s.Threads)
}

func appInit() { C.tt_app_init() }
func appRun()  { C.tt_app_run() }

func setStatus(s status, label string) {
	cs := C.CString(label)
	defer C.free(unsafe.Pointer(cs))
	C.tt_set_status(C.int(s), cs)
}

func playSound(name string) {
	cs := C.CString(name)
	defer C.free(unsafe.Pointer(cs))
	C.tt_play_sound(cs)
}

func accessibilityTrusted(prompt bool) bool { return C.tt_ax_trusted(cbool(prompt)) == 1 }
func inputMonitoringOK(prompt bool) bool    { return C.tt_listen_trusted(cbool(prompt)) == 1 }
func requestMicrophone()                    { C.tt_request_mic() }
func startHotkeyTap(code int, mask uint64) bool {
	return C.tt_start_hotkey_tap(C.int(code), C.uint64_t(mask)) == 0
}
func setHotkey(code int, mask uint64) {
	C.tt_set_hotkey(C.int(code), C.uint64_t(mask))
}

func setOverlayEnabled(on bool) { C.tt_set_overlay_enabled(cbool(on)) }

func typeText(s string) {
	cs := C.CString(s)
	defer C.free(unsafe.Pointer(cs))
	C.tt_type_text(cs)
}

func pasteText(s string, restoreMs int) {
	cs := C.CString(s)
	defer C.free(unsafe.Pointer(cs))
	C.tt_paste_text(cs, C.int(restoreMs))
}

func cbool(b bool) C.int {
	if b {
		return 1
	}
	return 0
}
