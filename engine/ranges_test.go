package main

import (
	"bytes"
	"context"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

func TestResumeAndFallback(t *testing.T) {
	data := bytes.Repeat([]byte("VideoGrab 🌊"), 1500000)
	for _, supports := range []bool{true, false} {
		var stopped, slow atomic.Bool
		var first atomic.Int32
		slow.Store(supports)
		s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if !supports {
				w.Write(data)
				return
			}
			var a, b int64
			fmt.Sscanf(r.Header.Get("Range"), "bytes=%d-%d", &a, &b)
			if b > 0 && a == 0 {
				first.Add(1)
			}
			if a > 0 && slow.Load() {
				select {
				case <-time.After(4 * time.Second):
				case <-r.Context().Done():
					return
				}
			}
			w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", a, b, len(data)))
			w.Header().Set("ETag", "\"fixed\"")
			w.WriteHeader(206)
			w.Write(data[a : b+1])
		}))
		defer s.Close()
		j := job{URL: s.URL, Destination: filepath.Join(t.TempDir(), "demo.mp4")}
		if supports {
			ctx, cancel := context.WithCancel(context.Background())
			e := download(ctx, j, func(v event) {
				if v.Bytes > 0 {
					stopped.Store(true)
					cancel()
				}
			})
			cancel()
			if e == nil || !stopped.Load() {
				t.Fatal("did not interrupt")
			}
			slow.Store(false)
		}
		if e := download(context.Background(), j, func(event) {}); e != nil {
			t.Fatal(e)
		}
		got, e := os.ReadFile(j.Destination)
		if e != nil || !bytes.Equal(data, got) || first.Load() > 1 {
			t.Fatalf("invalid resume: %v %d", e, first.Load())
		}
	}
}
func TestRefuseBadRange(t *testing.T) {
	s := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Range", "bytes 0-0/456")
		w.WriteHeader(206)
		w.Write([]byte{1})
	}))
	defer s.Close()
	dest := filepath.Join(t.TempDir(), "file")
	os.WriteFile(dest, []byte("original"), 0600)
	if download(context.Background(), job{URL: s.URL, Destination: dest}, func(event) {}) == nil {
		t.Fatal("accepted")
	}
	if b, _ := os.ReadFile(dest); string(b) != "original" {
		t.Fatal("replaced existing file")
	}
}

func TestRotatedCDN(t *testing.T) {
	const a = "https://a.bilivideo.com/path/id.m4s?deadline=1"
	const b = "https://b.bilivideo.cn/path/id.m4s?deadline=2"
	const tag = `"original"`
	id := checkpointID(a, tag, 42)
	if id != checkpointID(b, tag, 42) {
		t.Fatal("lost verified blocks on node change")
	}
	if id == checkpointID(b, tag, 43) || id == checkpointID(b, `"new"`, 42) ||
		id == checkpointID("https://x.bilivideo.com/b.m4s", tag, 42) ||
		id == checkpointID("https://notbilivideo.com/path/id.m4s", tag, 42) ||
		checkpointID(a, "", 42) == checkpointID(b, "", 42) {
		t.Fatal("unsafe checkpoint reuse")
	}
}
