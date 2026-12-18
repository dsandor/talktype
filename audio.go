package main

import (
	"fmt"
	"math"
	"sync"
	"sync/atomic"
	"unsafe"

	"github.com/gen2brain/malgo"
)

const sampleRate = 16000

// audioLevel holds the latest input peak (float32 bits, 0..1) for the overlay meter.
var audioLevel atomic.Uint32

// Recorder captures 16 kHz mono float32 from the default input device.
// The device is created once; the mic is only live between Start and Stop.
type Recorder struct {
	ctx *malgo.AllocatedContext
	dev *malgo.Device

	mu  sync.Mutex
	buf []float32
	on  bool
}

func NewRecorder() (*Recorder, error) {
	ctx, err := malgo.InitContext(nil, malgo.ContextConfig{}, nil)
	if err != nil {
		return nil, fmt.Errorf("audio context: %w", err)
	}
	r := &Recorder{ctx: ctx, buf: make([]float32, 0, sampleRate*30)}

	cfg := malgo.DefaultDeviceConfig(malgo.Capture)
	cfg.Capture.Format = malgo.FormatF32
	cfg.Capture.Channels = 1
	cfg.SampleRate = sampleRate

	cb := malgo.DeviceCallbacks{
		Data: func(_, in []byte, frames uint32) {
			if frames == 0 || len(in) < int(frames)*4 {
				return
			}
			samples := unsafe.Slice((*float32)(unsafe.Pointer(&in[0])), frames)
			r.mu.Lock()
			on := r.on
			if on {
				r.buf = append(r.buf, samples...)
			}
			r.mu.Unlock()
			if on {
				var peak float32
				for _, v := range samples {
					if v < 0 {
						v = -v
					}
					if v > peak {
						peak = v
					}
				}
				audioLevel.Store(math.Float32bits(peak))
			}
		},
	}
	dev, err := malgo.InitDevice(ctx.Context, cfg, cb)
	if err != nil {
		ctx.Uninit()
		ctx.Free()
		return nil, fmt.Errorf("audio device: %w", err)
	}
	r.dev = dev
	return r, nil
}

func (r *Recorder) Start() error {
	r.mu.Lock()
	r.buf = r.buf[:0]
	r.on = true
	r.mu.Unlock()
	return r.dev.Start()
}

// Stop ends capture and returns the recorded samples.
func (r *Recorder) Stop() []float32 {
	_ = r.dev.Stop()
	r.mu.Lock()
	defer r.mu.Unlock()
	r.on = false
	audioLevel.Store(0)
	out := make([]float32, len(r.buf))
	copy(out, r.buf)
	return out
}

func (r *Recorder) Close() {
	r.dev.Uninit()
	_ = r.ctx.Uninit()
	r.ctx.Free()
}
