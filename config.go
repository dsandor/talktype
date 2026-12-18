package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
)

type Config struct {
	Hotkey        string  `json:"hotkey"`         // right_option | right_command | right_control | right_shift | left_option | left_control | fn
	Engine        string  `json:"engine"`         // parakeet | whisper
	ModelDir      string  `json:"model_dir"`      // folder holding the ONNX files
	Language      string  `json:"language"`       // whisper only: "en", "es", … or "" for auto
	Output        string  `json:"output"`         // paste (clipboard + Cmd+V, restored) | type (synthetic keystrokes)
	Threads       int     `json:"threads"`        // inference threads
	Sounds        bool    `json:"sounds"`         // start/stop sounds
	TrailingSpace bool    `json:"trailing_space"` // add a space so back-to-back dictations join nicely
	MinSeconds    float64 `json:"min_seconds"`    // ignore clips shorter than this
	Overlay       bool    `json:"overlay"`        // floating indicator while listening / transcribing
}

func defaultConfig() Config {
	return Config{
		Hotkey:        "right_option",
		Engine:        "parakeet",
		ModelDir:      "~/Library/Application Support/TalkType/models/parakeet-v2",
		Output:        "paste",
		Threads:       4,
		Sounds:        true,
		TrailingSpace: true,
		MinSeconds:    0.3,
		Overlay:       true,
	}
}

func configPath() string {
	return expandHome("~/Library/Application Support/TalkType/config.json")
}

// loadConfig reads config.json, writing defaults the first time.
func loadConfig(path string) (Config, error) {
	cfg := defaultConfig()
	data, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		return cfg, saveConfig(path, cfg)
	}
	if err != nil {
		return cfg, err
	}
	if err := json.Unmarshal(data, &cfg); err != nil {
		return cfg, fmt.Errorf("parse %s: %w", path, err)
	}
	return cfg, nil
}

func saveConfig(path string, cfg Config) error {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return err
	}
	out, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(path, append(out, '\n'), 0o644)
}

// hotkeys maps a name to its macOS virtual keycode and device-specific modifier bit,
// so e.g. right Option is distinguished from left Option.
var hotkeys = map[string]struct {
	code int
	mask uint64
}{
	"right_option":  {61, 0x40},
	"left_option":   {58, 0x20},
	"right_command": {54, 0x10},
	"right_control": {62, 0x2000},
	"left_control":  {59, 0x01},
	"right_shift":   {60, 0x04},
	"fn":            {63, 0x800000},
}

func expandHome(p string) string {
	if strings.HasPrefix(p, "~/") {
		if h, err := os.UserHomeDir(); err == nil {
			return filepath.Join(h, p[2:])
		}
	}
	return p
}
