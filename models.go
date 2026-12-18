package main

import (
	"archive/tar"
	"bufio"
	"compress/bzip2"
	"fmt"
	"io"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"strings"
	"time"
)

// modelSpec describes a speech model TalkType can download and run.
type modelSpec struct {
	ID      string // folder name under models/, also what Settings sends back
	Label   string
	Engine  string // parakeet | whisper
	Tarball string // asset name (without .tar.bz2) in the sherpa-onnx asr-models release
}

// Keep this list in sync with the Model popup in bridge.m and with install.sh.
var models = []modelSpec{
	{"parakeet-v2", "Parakeet v2 (English)", "parakeet", "sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8"},
	{"parakeet-v3", "Parakeet v3 (25 languages)", "parakeet", "sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8"},
	{"whisper-turbo", "Whisper turbo (99 languages)", "whisper", "sherpa-onnx-whisper-turbo"},
}

const modelBaseURL = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/"

func modelsRoot() string {
	return expandHome("~/Library/Application Support/TalkType/models")
}

func modelByID(id string) (modelSpec, bool) {
	for _, m := range models {
		if m.ID == id {
			return m, true
		}
	}
	return modelSpec{}, false
}

// currentModelID maps the configured model folder back to a known model, or "custom".
func currentModelID(cfg Config) string {
	if m, ok := modelByID(filepath.Base(expandHome(cfg.ModelDir))); ok && m.Engine == cfg.Engine {
		return m.ID
	}
	return "custom"
}

// modelPresent reports whether dir looks like a usable model folder.
func modelPresent(dir string) bool {
	tokens, _ := filepath.Glob(filepath.Join(dir, "*tokens.txt"))
	onnx, _ := filepath.Glob(filepath.Join(dir, "*.onnx"))
	return len(tokens) > 0 && len(onnx) > 0
}

// downloadModel fetches and unpacks a model into dest. progress gets bytes
// downloaded and the total (-1 when the server doesn't say).
func downloadModel(spec modelSpec, dest string, progress func(done, total int64)) error {
	url := modelBaseURL + spec.Tarball + ".tar.bz2"
	resp, err := http.Get(url)
	if err != nil {
		return fmt.Errorf("download %s: %w", spec.ID, err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("download %s: %s", url, resp.Status)
	}

	parent := filepath.Dir(dest)
	if err := os.MkdirAll(parent, 0o755); err != nil {
		return err
	}
	// Clear leftovers from a download that was interrupted earlier.
	if stale, _ := filepath.Glob(filepath.Join(parent, ".download-*")); len(stale) > 0 {
		for _, s := range stale {
			_ = os.RemoveAll(s)
		}
	}
	tmp, err := os.MkdirTemp(parent, ".download-")
	if err != nil {
		return err
	}
	defer os.RemoveAll(tmp)

	cr := &countingReader{r: resp.Body, total: resp.ContentLength, fn: progress}
	tr := tar.NewReader(bzip2.NewReader(bufio.NewReaderSize(cr, 1<<20)))
	for {
		h, err := tr.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			return fmt.Errorf("unpack %s: %w", spec.ID, err)
		}
		if h.Typeflag != tar.TypeReg {
			continue
		}
		// Entries look like "<tarball-name>/encoder.int8.onnx": drop the top folder.
		parts := strings.SplitN(path.Clean(h.Name), "/", 2)
		if len(parts) < 2 {
			continue
		}
		rel := parts[1]
		if rel == "" || rel == ".." || strings.HasPrefix(rel, "../") || strings.Contains(rel, "/../") || strings.HasPrefix(rel, "test_wavs") {
			continue
		}
		target := filepath.Join(tmp, filepath.FromSlash(rel))
		if err := os.MkdirAll(filepath.Dir(target), 0o755); err != nil {
			return err
		}
		f, err := os.Create(target)
		if err != nil {
			return err
		}
		_, err = io.Copy(f, tr)
		if cerr := f.Close(); err == nil {
			err = cerr
		}
		if err != nil {
			return fmt.Errorf("unpack %s: %w", spec.ID, err)
		}
	}

	// Keep only the int8 weights when present (they're what TalkType loads).
	if int8s, _ := filepath.Glob(filepath.Join(tmp, "*int8*.onnx")); len(int8s) > 0 {
		for _, pat := range []string{"*.onnx", "*.weights"} {
			all, _ := filepath.Glob(filepath.Join(tmp, pat))
			for _, f := range all {
				if !strings.Contains(filepath.Base(f), "int8") {
					_ = os.Remove(f)
				}
			}
		}
	}
	if !modelPresent(tmp) {
		return fmt.Errorf("download %s: archive had no model files", spec.ID)
	}
	if err := os.WriteFile(filepath.Join(tmp, ".complete"), nil, 0o644); err != nil {
		return err
	}
	if err := os.RemoveAll(dest); err != nil {
		return err
	}
	return os.Rename(tmp, dest)
}

// countingReader reports download progress a few times a second.
type countingReader struct {
	r     io.Reader
	done  int64
	total int64
	last  time.Time
	fn    func(done, total int64)
}

func (c *countingReader) Read(p []byte) (int, error) {
	n, err := c.r.Read(p)
	c.done += int64(n)
	if c.fn != nil && (time.Since(c.last) > 300*time.Millisecond || err == io.EOF) {
		c.last = time.Now()
		c.fn(c.done, c.total)
	}
	return n, err
}
