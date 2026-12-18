package main

import (
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"

	sherpa "github.com/k2-fsa/sherpa-onnx-go-macos"
)

// Transcriber wraps a sherpa-onnx offline recognizer (Parakeet TDT or Whisper).
type Transcriber struct {
	mu sync.Mutex
	r  *sherpa.OfflineRecognizer
}

func NewTranscriber(cfg Config) (*Transcriber, error) {
	dir := expandHome(cfg.ModelDir)
	if _, err := os.Stat(dir); err != nil {
		return nil, fmt.Errorf("model dir %s not found", dir)
	}

	c := sherpa.OfflineRecognizerConfig{}
	c.FeatConfig = sherpa.FeatureConfig{SampleRate: sampleRate, FeatureDim: 80}
	c.DecodingMethod = "greedy_search"
	c.ModelConfig.NumThreads = cfg.Threads
	c.ModelConfig.Provider = "cpu" // int8 ONNX on Apple Silicon CPU is the fast path

	tokens, err := find(dir, "*tokens.txt")
	if err != nil {
		return nil, err
	}
	c.ModelConfig.Tokens = tokens

	switch cfg.Engine {
	case "parakeet":
		enc, err1 := find(dir, "encoder*.onnx")
		dec, err2 := find(dir, "decoder*.onnx")
		join, err3 := find(dir, "joiner*.onnx")
		if err := firstErr(err1, err2, err3); err != nil {
			return nil, err
		}
		c.ModelConfig.Transducer = sherpa.OfflineTransducerModelConfig{Encoder: enc, Decoder: dec, Joiner: join}
		c.ModelConfig.ModelType = "nemo_transducer"
	case "whisper":
		enc, err1 := find(dir, "*encoder*.onnx")
		dec, err2 := find(dir, "*decoder*.onnx")
		if err := firstErr(err1, err2); err != nil {
			return nil, err
		}
		c.ModelConfig.Whisper = sherpa.OfflineWhisperModelConfig{
			Encoder:      enc,
			Decoder:      dec,
			Language:     cfg.Language,
			Task:         "transcribe",
			TailPaddings: -1,
		}
	default:
		return nil, fmt.Errorf("unknown engine %q (use parakeet or whisper)", cfg.Engine)
	}

	r := sherpa.NewOfflineRecognizer(&c)
	if r == nil {
		return nil, fmt.Errorf("failed to load model from %s", dir)
	}
	t := &Transcriber{r: r}
	t.Transcribe(make([]float32, sampleRate/2)) // warm-up so the first real dictation is fast
	return t, nil
}

func (t *Transcriber) Transcribe(samples []float32) string {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.r == nil {
		return ""
	}
	s := sherpa.NewOfflineStream(t.r)
	defer sherpa.DeleteOfflineStream(s)
	s.AcceptWaveform(sampleRate, samples)
	t.r.Decode(s)
	return strings.TrimSpace(s.GetResult().Text)
}

func (t *Transcriber) Close() {
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.r != nil {
		sherpa.DeleteOfflineRecognizer(t.r)
		t.r = nil
	}
}

// find returns the best match for pattern in dir, preferring int8 files.
func find(dir, pattern string) (string, error) {
	matches, _ := filepath.Glob(filepath.Join(dir, pattern))
	if len(matches) == 0 {
		return "", fmt.Errorf("no %s in %s", pattern, dir)
	}
	sort.SliceStable(matches, func(i, j int) bool {
		return strings.Contains(matches[i], "int8") && !strings.Contains(matches[j], "int8")
	})
	return matches[0], nil
}

func firstErr(errs ...error) error {
	for _, e := range errs {
		if e != nil {
			return e
		}
	}
	return nil
}
