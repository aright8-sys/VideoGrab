// Each worker owns one job. Losing its stdin cancels the job, even when the
// parent is killed. Secrets and signed media addresses never enter argv.
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

type job struct {
	ID, Method, URL, Destination, Proxy, FFmpeg string
	Headers                                     map[string]string
	Alternatives                                []string
	Audio                                       bool
	Files                                       []int
}
type event struct {
	ID                  string
	Event               string
	Bytes, Total, Speed int64
	Message             string
	Files               []entry `json:",omitempty"`
}
type entry struct {
	Index int
	Path  string
	Size  int64
}
type operation func(context.Context, job, func(event)) error

var methods = map[string]operation{"task.start": download}

func main() {
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	rd := bufio.NewReader(io.LimitReader(os.Stdin, 1<<20))
	line, err := rd.ReadBytes('\n')
	var j job
	if err != nil || json.Unmarshal(line, &j) != nil || j.ID == "" {
		os.Exit(2)
	}
	go func() { rd.ReadByte(); cancel() }()
	out := json.NewEncoder(os.Stdout)
	var mu sync.Mutex
	emit := func(e event) {
		mu.Lock()
		defer mu.Unlock()
		e.ID = j.ID
		if out.Encode(e) != nil {
			cancel()
		}
	}
	emit(event{Event: "engine.hello", Message: "1"})
	action, ok := methods[j.Method]
	if !ok {
		err = errors.New("不支持的任务类型")
	} else {
		err = action(ctx, j, emit)
	}
	if err != nil {
		var u *url.Error
		if errors.As(err, &u) {
			err = u.Err
		}
		emit(event{Event: "task.failed", Message: err.Error()})
	} else {
		emit(event{Event: "task.done", Message: filepath.Base(j.Destination)})
	}
}

type client struct {
	*http.Client
	job
}

func (c client) get(ctx context.Context, source string, start, end int64, tag string) (*http.Response, error) {
	r, err := http.NewRequestWithContext(ctx, "GET", source, nil)
	if err != nil {
		return nil, errors.New("媒体地址无效")
	}
	for k, v := range c.Headers {
		r.Header.Set(k, v)
	}
	r.Header.Set("Accept-Encoding", "identity")
	if end >= 0 {
		r.Header.Set("Range", fmt.Sprintf("bytes=%d-%d", start, end))
	}
	if tag != "" {
		r.Header.Set("If-Range", tag)
	}
	return c.Do(r)
}
func (c client) choose(ctx context.Context) string {
	if len(c.Alternatives) == 0 {
		return c.URL
	}
	ctx, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	win := make(chan string, 1)
	for _, s := range append([]string{c.URL}, c.Alternatives...) {
		go func(s string) {
			r, err := c.get(ctx, s, 0, 131071, "")
			if err != nil {
				return
			}
			defer r.Body.Close()
			if r.StatusCode == 206 {
				if _, err = io.CopyN(io.Discard, r.Body, 131072); err == nil {
					select {
					case win <- s:
					default:
					}
				}
			}
		}(s)
	}
	select {
	case s := <-win:
		return s
	case <-ctx.Done():
		return c.URL
	}
}

func monitor(ctx context.Context, done, total *atomic.Int64, emit func(event)) func() {
	ctx, cancel := context.WithCancel(ctx)
	stopped := make(chan struct{})
	go func() {
		defer close(stopped)
		tick := time.NewTicker(200 * time.Millisecond)
		defer tick.Stop()
		prev := done.Load()
		for {
			select {
			case <-ctx.Done():
				return
			case <-tick.C:
				n := done.Load()
				emit(event{Event: "task.progress", Bytes: n, Total: total.Load(), Speed: max(0, n-prev) * 5})
				prev = n
			}
		}
	}()
	return func() { cancel(); <-stopped }
}

func download(ctx context.Context, j job, emit func(event)) error {
	tr := http.DefaultTransport.(*http.Transport).Clone()
	tr.Proxy = nil
	tr.ResponseHeaderTimeout = 18 * time.Second
	tr.MaxIdleConnsPerHost = 8
	if j.Proxy != "" {
		u, e := url.Parse(j.Proxy)
		if e != nil || u.Host == "" {
			return errors.New("请检查代理地址")
		}
		tr.Proxy = http.ProxyURL(u)
	}
	defer tr.CloseIdleConnections()
	c := client{&http.Client{Transport: tr, CheckRedirect: func(r *http.Request, past []*http.Request) error {
		if len(past) > 8 {
			return errors.New("重定向次数过多")
		}
		if r.URL.Hostname() != past[0].URL.Hostname() {
			r.Header.Del("Cookie")
			r.Header.Del("Authorization")
		}
		return nil
	}}, j}
	c.URL = c.choose(ctx)
	part := j.Destination + ".vgpart"
	f, err := os.OpenFile(part, os.O_CREATE|os.O_RDWR|syscall.O_NOFOLLOW, 0600)
	if err != nil {
		return err
	}
	defer f.Close()
	if syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB) != nil {
		return errors.New("文件正在下载，请稍后重试")
	}
	if err = c.transfer(ctx, f, emit); err != nil {
		return err
	}
	if err = f.Sync(); err != nil {
		return err
	}
	if err = ctx.Err(); err != nil {
		return err
	}
	if j.Audio {
		tmp := part + ".mp3"
		defer os.Remove(tmp)
		if exec.CommandContext(ctx, j.FFmpeg, "-nostdin", "-y", "-i", part, "-vn", "-c:a", "libmp3lame", "-q:a", "0", tmp).Run() != nil {
			return errors.New("音频转换失败，请检查 ffmpeg")
		}
		if err = os.Rename(tmp, j.Destination); err != nil {
			return err
		}
		os.Remove(part)
	} else if err = os.Rename(part, j.Destination); err != nil {
		return err
	}
	os.Remove(part + ".json")
	return nil
}
func wait(ctx context.Context, d time.Duration) error {
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-time.After(d):
		return nil
	}
}
func retryStatus(code int) bool { return code == 403 || code == 429 || code >= 500 }
func (c client) transfer(ctx context.Context, f *os.File, emit func(event)) error {
	var r *http.Response
	var err error
	for i := 0; i < 4; i++ {
		if i > 0 {
			if err = wait(ctx, time.Second<<(i-1)); err != nil {
				return err
			}
		}
		r, err = c.get(ctx, c.URL, 0, 0, "")
		if err == nil && !retryStatus(r.StatusCode) {
			break
		}
		if err == nil {
			r.Body.Close()
			err = fmt.Errorf("服务器返回 HTTP %d", r.StatusCode)
		}
	}
	if err != nil {
		return err
	}
	defer r.Body.Close()
	var total, done atomic.Int64
	if r.StatusCode == 200 {
		os.Remove(f.Name() + ".json")
		if err = f.Truncate(0); err != nil {
			return err
		}
		total.Store(r.ContentLength)
		defer monitor(ctx, &done, &total, emit)()
		n, e := io.Copy(io.MultiWriter(f, counter{&done}), r.Body)
		if e != nil {
			return e
		}
		if n < 1 || (r.ContentLength > 0 && r.ContentLength != n) {
			return io.ErrUnexpectedEOF
		}
		return nil
	}
	var size int64
	if _, err = fmt.Sscanf(r.Header.Get("Content-Range"), "bytes 0-0/%d", &size); r.StatusCode != 206 || err != nil || size < 1 {
		return fmt.Errorf("无法读取媒体范围（HTTP %d）", r.StatusCode)
	}
	tag := r.Header.Get("ETag")
	if tag == "" || strings.HasPrefix(tag, "W/") {
		tag = r.Header.Get("Last-Modified")
	}
	r.Body.Close()
	total.Store(size)
	return c.ranges(ctx, f, tag, &done, &total, emit)
}

type counter struct{ n *atomic.Int64 }

func (w counter) Write(p []byte) (int, error) { w.n.Add(int64(len(p))); return len(p), nil }
