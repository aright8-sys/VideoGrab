package main

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const block int64 = 2 << 20

type checkpoint struct {
	Identity [32]byte
	Complete map[int64][32]byte
}

func (m checkpoint) save(path string) error {
	b, e := json.Marshal(m)
	if e != nil {
		return e
	}
	if e = os.WriteFile(path+".new", b, 0600); e != nil {
		return e
	}
	return os.Rename(path+".new", path)
}

type piece struct {
	offset int64
	data   []byte
	err    error
}

func (c client) fetch(ctx context.Context, tag string, offset, size int64) piece {
	end := min(size, offset+block) - 1
	p := piece{offset: offset, data: make([]byte, end-offset+1)}
	for attempt := 0; attempt < 4; attempt++ {
		if attempt > 0 {
			if err := wait(ctx, time.Second<<(attempt-1)); err != nil {
				p.err = err
				break
			}
		}
		sub, cancel := context.WithTimeout(ctx, time.Duration(25+attempt*20)*time.Second)
		r, err := c.get(sub, c.URL, offset, end, tag)
		if err != nil {
			p.err = err
			cancel()
			continue
		}
		if retryStatus(r.StatusCode) {
			p.err = fmt.Errorf("服务器返回 HTTP %d", r.StatusCode)
			r.Body.Close()
			cancel()
			continue
		}
		if r.StatusCode != 206 || r.Header.Get("Content-Range") != fmt.Sprintf("bytes %d-%d/%d", offset, end, size) {
			p.err = errors.New("文件已变化或服务器返回错误的分段，请重试")
			r.Body.Close()
			cancel()
			break
		}
		_, p.err = io.ReadFull(r.Body, p.data)
		r.Body.Close()
		cancel()
		if p.err == nil {
			break
		}
	}
	return p
}

// Signed Bilibili URLs rotate on each resolution. Only collapse their host/query
// for the same media path with a strong entity tag and matching byte length.
func checkpointID(source, tag string, size int64) [32]byte {
	if u, err := url.Parse(source); err == nil && u.Scheme == "https" &&
		strings.HasSuffix(u.Path, ".m4s") && len(tag) > 2 && tag[0] == '"' && tag[len(tag)-1] == '"' {
		host := strings.ToLower(u.Hostname())
		if strings.HasSuffix(host, ".bilivideo.com") || strings.HasSuffix(host, ".bilivideo.cn") {
			source = "bili:" + u.EscapedPath()
		}
	}
	return sha256.Sum256([]byte(fmt.Sprintf("%s\n%s\n%d", source, tag, size)))
}

// A single coordinator commits blocks. Idle workers split the largest run,
// then race stragglers. Only the first verified copy advances the checkpoint.
func (c client) ranges(ctx context.Context, f *os.File, tag string, done, total *atomic.Int64, emit func(event)) error {
	size := total.Load()
	if size > 1<<42 {
		return errors.New("单个文件超过 4 TB")
	}
	path := f.Name() + ".json"
	identity := checkpointID(c.URL, tag, size)
	var m checkpoint
	b, _ := os.ReadFile(path)
	if json.Unmarshal(b, &m) != nil || m.Identity != identity || m.Complete == nil {
		m = checkpoint{identity, make(map[int64][32]byte)}
		if e := f.Truncate(0); e != nil {
			return e
		}
	}
	if e := f.Truncate(size); e != nil {
		return e
	}
	check := make([]byte, block)
	for off, hash := range m.Complete {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if off < 0 || off >= size || off%block != 0 {
			delete(m.Complete, off)
			continue
		}
		buf := check[:min(size-off, block)]
		if _, e := f.ReadAt(buf, off); e != nil || sha256.Sum256(buf) != hash {
			delete(m.Complete, off)
		} else {
			done.Add(int64(len(buf)))
		}
	}
	if err := m.save(path); err != nil {
		return err
	}
	defer monitor(ctx, done, total, emit)()
	ctx, cancel := context.WithCancel(ctx)
	var wg sync.WaitGroup
	defer func() { cancel(); wg.Wait() }()
	type span struct{ start, end int64 }
	var runs []span
	for off := int64(0); off < size; off += block {
		if _, present := m.Complete[off]; present {
			continue
		}
		if n := len(runs); n > 0 && runs[n-1].end == off {
			runs[n-1].end += block
		} else {
			runs = append(runs, span{off, off + block})
		}
	}
	results := make(chan piece, 8)
	started := map[int64]time.Time{}
	active := map[int64]int{}
	count := 0
	launch := func(off int64) {
		if active[off] == 0 {
			started[off] = time.Now()
		}
		active[off]++
		count++
		wg.Add(1)
		go func() { defer wg.Done(); results <- c.fetch(ctx, tag, off, size) }()
	}
	tick := time.NewTicker(time.Second)
	defer tick.Stop()
	for done.Load() < size {
		for count < 8 && len(runs) > 0 {
			i := 0
			for k, r := range runs {
				if r.end-r.start > runs[i].end-runs[i].start {
					i = k
				}
			}
			r := runs[i]
			mid := r.start + ((r.end-r.start)/block/2)*block
			launch(mid)
			runs[i] = runs[len(runs)-1]
			runs = runs[:len(runs)-1]
			if mid > r.start {
				runs = append(runs, span{r.start, mid})
			}
			if mid+block < r.end {
				runs = append(runs, span{mid + block, r.end})
			}
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-tick.C:
			for off, t := range started {
				if count < 8 && active[off] == 1 && time.Since(t) > 4*time.Second {
					launch(off)
				}
			}
		case p := <-results:
			count--
			active[p.offset]--
			if _, ok := m.Complete[p.offset]; ok {
				continue
			}
			if p.err != nil {
				if active[p.offset] > 0 {
					continue
				}
				return p.err
			}
			delete(started, p.offset)
			if _, err := f.WriteAt(p.data, p.offset); err != nil {
				return err
			}
			m.Complete[p.offset] = sha256.Sum256(p.data)
			if err := m.save(path); err != nil {
				return err
			}
			done.Add(int64(len(p.data)))
		}
	}
	return nil
}
