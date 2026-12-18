// TalkType — push-to-talk dictation for macOS.
//
// Hold the hotkey (default: right Option), speak, release: the transcript is
// inserted into whatever text field, editor or terminal has focus.
// Double-tap the hotkey for hands-free mode; tap once more to finish.
package main

import (
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"runtime"
	"strings"
	"time"
)

// version is overridden at link time: -ldflags "-X main.version=1.2.3"
var version = "0.1.0"

const (
	tapThreshold    = 250 * time.Millisecond // shorter presses count as taps
	doubleTapWindow = 450 * time.Millisecond
)

func init() {
	// Cocoa and the event tap's run loop must live on the main OS thread.
	runtime.LockOSThread()
}

func main() {
	cfgPath := flag.String("config", configPath(), "path to config.json")
	showVersion := flag.Bool("version", false, "print version and exit")
	engine := flag.String("engine", "", "override engine: parakeet | whisper")
	modelDir := flag.String("model-dir", "", "override model directory")
	hotkey := flag.String("hotkey", "", "override hotkey: right_option | right_command | right_control | right_shift | left_option | left_control | fn")
	output := flag.String("output", "", "override output mode: paste | type")
	save := flag.Bool("save", false, "write the overrides to config.json and exit")
	flag.Parse()
	if *showVersion {
		fmt.Println("talktype", version)
		return
	}
	log.SetFlags(log.LstdFlags | log.Lmicroseconds)
	if f, err := os.OpenFile(expandHome("~/Library/Logs/TalkType.log"), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o644); err == nil {
		log.SetOutput(io.MultiWriter(os.Stderr, f))
	}

	cfg, err := loadConfig(*cfgPath)
	if err != nil {
		log.Printf("config: %v (using defaults)", err)
	}
	for _, o := range []struct {
		dst *string
		v   string
	}{
		{&cfg.Engine, *engine}, {&cfg.ModelDir, *modelDir}, {&cfg.Hotkey, *hotkey}, {&cfg.Output, *output},
	} {
		if o.v != "" {
			*o.dst = o.v
		}
	}
	if *save {
		if err := saveConfig(*cfgPath, cfg); err != nil {
			log.Fatal(err)
		}
		fmt.Println("saved", *cfgPath)
		return
	}

	appInit()
	app := &App{cfg: cfg, cfgPath: *cfgPath, jobs: make(chan []float32, 4)}
	appRef = app
	go app.boot()
	appRun() // never returns
}

type App struct {
	cfg     Config
	cfgPath string
	rec     *Recorder
	stt     *Transcriber
	jobs    chan []float32
}

// applySettings persists UI changes and updates the live hotkey tap.
func (a *App) applySettings(hotkey, output string, sounds, trailing bool) error {
	hk, ok := hotkeys[hotkey]
	if !ok {
		return fmt.Errorf("unknown hotkey %q", hotkey)
	}
	if output != "paste" && output != "type" {
		return fmt.Errorf("unknown output %q", output)
	}
	a.cfg.Hotkey = hotkey
	a.cfg.Output = output
	a.cfg.Sounds = sounds
	a.cfg.TrailingSpace = trailing
	if err := saveConfig(a.cfgPath, a.cfg); err != nil {
		return err
	}
	setHotkey(hk.code, hk.mask)
	a.ready()
	return nil
}

func (a *App) fail(msg string, err error) {
	log.Printf("%s: %v", msg, err)
	setStatus(stError, msg+" — see ~/Library/Logs/TalkType.log")
}

func (a *App) boot() {
	hk, ok := hotkeys[a.cfg.Hotkey]
	if !ok {
		a.fail("Unknown hotkey "+a.cfg.Hotkey, fmt.Errorf("valid: right_option, right_command, right_control, right_shift, left_option, left_control, fn"))
		return
	}

	// Ask for everything up front so the prompts don't interrupt the first dictation.
	requestMicrophone()
	inputMonitoringOK(true)
	accessibilityTrusted(true)

	setStatus(stBusy, "Loading model…")
	start := time.Now()
	stt, err := NewTranscriber(a.cfg)
	if err != nil {
		a.fail("Model failed to load", err)
		return
	}
	a.stt = stt
	log.Printf("model loaded in %s (%s, %s)", time.Since(start).Round(time.Millisecond), a.cfg.Engine, expandHome(a.cfg.ModelDir))

	rec, err := NewRecorder()
	if err != nil {
		a.fail("Microphone unavailable", err)
		return
	}
	a.rec = rec

	// The tap fails until Input Monitoring is granted; keep retrying.
	for !startHotkeyTap(hk.code, hk.mask) {
		setStatus(stError, "Grant Input Monitoring + Accessibility, then relaunch")
		time.Sleep(2 * time.Second)
	}
	if !accessibilityTrusted(false) {
		log.Printf("warning: Accessibility not granted yet; text can't be inserted until it is")
	}

	go a.worker()
	a.ready()
	log.Printf("ready — hold %s to talk", a.cfg.Hotkey)
	a.loop()
}

func (a *App) ready() {
	setStatus(stIdle, "Ready — hold "+strings.ReplaceAll(a.cfg.Hotkey, "_", " ")+" to talk")
}

// loop is the push-to-talk state machine.
func (a *App) loop() {
	var recording, locked bool
	var pressedAt, lastTap time.Time

	stop := func(keep bool) {
		samples := a.rec.Stop()
		recording, locked = false, false
		if a.cfg.Sounds {
			playSound("Pop")
		}
		if keep && float64(len(samples))/sampleRate >= a.cfg.MinSeconds {
			a.jobs <- samples
		} else {
			a.ready()
		}
	}

	for ev := range hotkeyEvents {
		switch ev {
		case hkDown:
			if locked { // tap ends hands-free mode
				stop(true)
				continue
			}
			if recording {
				continue
			}
			if err := a.rec.Start(); err != nil {
				a.fail("Couldn't start microphone", err)
				continue
			}
			recording, pressedAt = true, time.Now()
			setStatus(stRecording, "Listening…")
			if a.cfg.Sounds {
				playSound("Tink")
			}

		case hkUp:
			if !recording || locked {
				continue
			}
			if time.Since(pressedAt) < tapThreshold {
				if time.Since(lastTap) < doubleTapWindow {
					locked = true // double-tap: keep listening hands-free
					lastTap = time.Time{}
					setStatus(stLocked, "Hands-free — tap to finish")
					continue
				}
				lastTap = time.Now()
				a.rec.Stop() // single short tap: discard
				recording = false
				a.ready()
				continue
			}
			stop(true)

		case hkOther:
			if recording && !locked { // looks like a keyboard shortcut, not dictation
				a.rec.Stop()
				recording = false
				a.ready()
			}
		}
	}
}

// worker transcribes clips in order and inserts the text.
func (a *App) worker() {
	for samples := range a.jobs {
		setStatus(stBusy, "Transcribing…")
		t0 := time.Now()
		text := cleanup(a.stt.Transcribe(samples))
		log.Printf("%.1fs audio → %s: %q", float64(len(samples))/sampleRate, time.Since(t0).Round(time.Millisecond), text)
		if text != "" {
			if a.cfg.TrailingSpace {
				text += " "
			}
			if a.cfg.Output == "type" {
				typeText(text)
			} else {
				pasteText(text, 400)
			}
		}
		a.ready()
	}
}

func cleanup(s string) string {
	s = strings.Join(strings.Fields(s), " ")
	if s == "." || s == "," {
		return ""
	}
	return s
}
