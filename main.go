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
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

// version is overridden at link time: -ldflags "-X main.version=1.2.3"
var version = "0.2.0"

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
	mu      sync.RWMutex // guards cfg
	cfg     Config
	cfgPath string
	rec     *Recorder
	jobs    chan []float32

	sttMu   sync.Mutex // guards stt (held while transcribing and while swapping models)
	stt     *Transcriber
	loading atomic.Bool // a model is downloading or loading
}

// conf returns a snapshot of the current settings.
func (a *App) conf() Config {
	a.mu.RLock()
	defer a.mu.RUnlock()
	return a.cfg
}

// uiSettings is what the Settings window sends back on Save.
type uiSettings struct {
	Hotkey, Output, Model     string
	Threads                   int
	Sounds, Trailing, Overlay bool
}

// applySettings persists UI changes, updates the live hotkey tap, and swaps the
// speech model in the background when the model or thread count changed.
func (a *App) applySettings(s uiSettings) error {
	hk, ok := hotkeys[s.Hotkey]
	if !ok {
		return fmt.Errorf("unknown hotkey %q", s.Hotkey)
	}
	if s.Output != "paste" && s.Output != "type" {
		return fmt.Errorf("unknown output %q", s.Output)
	}
	if s.Threads < 1 || s.Threads > 32 {
		return fmt.Errorf("threads must be 1-32, got %d", s.Threads)
	}

	a.mu.Lock()
	a.cfg.Hotkey = s.Hotkey
	a.cfg.Output = s.Output
	a.cfg.Sounds = s.Sounds
	a.cfg.TrailingSpace = s.Trailing
	a.cfg.Overlay = s.Overlay
	cfg := a.cfg
	a.mu.Unlock()
	if err := saveConfig(a.cfgPath, cfg); err != nil {
		return err
	}
	setHotkey(hk.code, hk.mask)
	setOverlayEnabled(cfg.Overlay)

	// Model / threads: only saved once the new model has actually loaded.
	next := cfg
	next.Threads = s.Threads
	if spec, ok := modelByID(s.Model); ok && s.Model != currentModelID(cfg) {
		next.Engine = spec.Engine
		next.ModelDir = filepath.Join(modelsRoot(), spec.ID)
	}
	a.sttMu.Lock()
	missing := a.stt == nil // startup load failed: saving retries it
	a.sttMu.Unlock()
	if missing || next.Engine != cfg.Engine || next.ModelDir != cfg.ModelDir || next.Threads != cfg.Threads {
		if !a.loading.CompareAndSwap(false, true) {
			return fmt.Errorf("a model is still loading; change the model again once it finishes")
		}
		go a.switchModel(next)
		return nil
	}
	a.ready()
	return nil
}

// loadModel downloads the model if it's a known one that isn't on disk yet, then loads it.
func (a *App) loadModel(cfg Config) (*Transcriber, error) {
	dir := expandHome(cfg.ModelDir)
	if !modelPresent(dir) {
		spec, ok := modelByID(filepath.Base(dir))
		if !ok {
			return nil, fmt.Errorf("no model in %s", dir)
		}
		log.Printf("downloading %s to %s", spec.ID, dir)
		err := downloadModel(spec, dir, func(done, total int64) {
			if total > 0 {
				setStatus(stBusy, fmt.Sprintf("Downloading %s… %d%%", spec.Label, done*100/total))
			} else {
				setStatus(stBusy, fmt.Sprintf("Downloading %s… %d MB", spec.Label, done>>20))
			}
		})
		if err != nil {
			return nil, err
		}
	}
	setStatus(stBusy, "Loading model…")
	start := time.Now()
	stt, err := NewTranscriber(cfg)
	if err != nil {
		return nil, err
	}
	log.Printf("model loaded in %s (%s, %s, %d threads)", time.Since(start).Round(time.Millisecond), cfg.Engine, dir, cfg.Threads)
	return stt, nil
}

// switchModel loads next's model and, only if that works, makes it current.
// The previous model keeps serving dictations until the swap. Caller sets a.loading.
func (a *App) switchModel(next Config) {
	stt, err := a.loadModel(next)
	a.loading.Store(false)
	if err != nil {
		a.fail("Couldn't switch model (still using the previous one)", err)
		return
	}
	a.sttMu.Lock()
	old := a.stt
	a.stt = stt
	a.sttMu.Unlock()
	if old != nil {
		old.Close()
	}

	a.mu.Lock()
	a.cfg.Engine, a.cfg.ModelDir, a.cfg.Threads = next.Engine, next.ModelDir, next.Threads
	cfg := a.cfg
	a.mu.Unlock()
	if err := saveConfig(a.cfgPath, cfg); err != nil {
		log.Printf("settings: %v", err)
	}
	a.ready()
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

	setOverlayEnabled(a.cfg.Overlay)
	a.loading.Store(true)
	stt, err := a.loadModel(a.conf())
	a.loading.Store(false)
	if err != nil {
		// Keep going: the hotkey and Settings still work, and picking a model
		// in Settings retries the download.
		a.fail("Model failed to load — pick one in Settings", err)
	}
	a.sttMu.Lock()
	a.stt = stt
	a.sttMu.Unlock()

	rec, err := NewRecorder()
	if err != nil {
		a.fail("Microphone unavailable", err)
		return
	}
	a.rec = rec

	// The tap fails until Input Monitoring is granted; keep retrying.
	for !startHotkeyTap(hk.code, hk.mask) {
		setStatus(stError, "Grant Input Monitoring + Device Control, then relaunch")
		time.Sleep(2 * time.Second)
	}
	if !accessibilityTrusted(false) {
		log.Printf("warning: Device Control (Accessibility) not granted yet; text can't be inserted until it is")
	}

	go a.worker()
	if stt != nil {
		a.ready()
		log.Printf("ready — hold %s to talk", a.cfg.Hotkey)
	}
	a.loop()
}

func (a *App) ready() {
	if a.loading.Load() {
		return // keep the download / loading status on screen
	}
	setStatus(stIdle, "Ready — hold "+strings.ReplaceAll(a.conf().Hotkey, "_", " ")+" to talk")
}

// loop is the push-to-talk state machine.
func (a *App) loop() {
	var recording, locked bool
	var pressedAt, lastTap time.Time

	stop := func(keep bool) {
		samples := a.rec.Stop()
		recording, locked = false, false
		cfg := a.conf()
		if cfg.Sounds {
			playSound("Pop")
		}
		if keep && float64(len(samples))/sampleRate >= cfg.MinSeconds {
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
			if a.conf().Sounds {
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
		a.sttMu.Lock()
		if a.stt == nil {
			a.sttMu.Unlock()
			setStatus(stError, "No speech model loaded — pick one in Settings")
			continue
		}
		text := cleanup(a.stt.Transcribe(samples))
		a.sttMu.Unlock()
		cfg := a.conf()
		log.Printf("%.1fs audio → %s: %q", float64(len(samples))/sampleRate, time.Since(t0).Round(time.Millisecond), text)
		if text != "" {
			if cfg.TrailingSpace {
				text += " "
			}
			if cfg.Output == "type" {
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
