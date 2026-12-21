package main

import (
	"context"
	"errors"
	"github.com/anacrolix/torrent"
	"github.com/anacrolix/torrent/metainfo"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"time"
)

func init() {
	methods["torrent.list"] = runTorrent
	methods["torrent.start"] = runTorrent
}

func torrentSpec(source string) (*torrent.TorrentSpec, bool, error) {
	if strings.HasPrefix(source, "magnet:?") {
		spec, e := torrent.TorrentSpecFromMagnetUri(source)
		if e != nil {
			return nil, false, errors.New("磁力链接无效")
		}
		spec.Sources = nil
		spec.PeerAddrs = nil
		return spec, false, nil
	}
	if !filepath.IsAbs(source) || strings.ToLower(filepath.Ext(source)) != ".torrent" {
		return nil, false, errors.New("请选择本地种子文件")
	}
	info, e := os.Stat(source)
	if e != nil || !info.Mode().IsRegular() || info.Size() > 32<<20 {
		return nil, false, errors.New("无法读取种子文件，文件需小于 32 MB")
	}
	mi, e := metainfo.LoadFromFile(source)
	if e != nil {
		return nil, false, errors.New("种子文件格式错误")
	}
	meta, e := mi.UnmarshalInfo()
	if e != nil {
		return nil, false, errors.New("种子信息无效")
	}
	spec, e := torrent.TorrentSpecFromMetaInfoErr(mi)
	if e != nil {
		return nil, false, errors.New("无法解析种子信息")
	}
	private := meta.Private != nil && *meta.Private
	if private {
		spec.DhtNodes = nil
		spec.Webseeds = nil
		spec.PeerAddrs = nil
	}
	return spec, private, nil
}
func runTorrent(ctx context.Context, j job, emit func(event)) error {
	spec, private, err := torrentSpec(j.URL)
	if err != nil {
		return err
	}
	preview := j.Method == "torrent.list"
	dir := j.Destination
	if preview {
		dir, err = os.MkdirTemp("", "vg-preview-*")
		if err != nil {
			return err
		}
		defer os.RemoveAll(dir)
	} else if err = os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	cfg := torrent.NewDefaultClientConfig()
	cfg.ListenPort = 0
	cfg.DataDir = dir
	cfg.NoUpload = true
	cfg.Seed = false
	cfg.NoDefaultPortForwarding = true
	cfg.NoDHT = private || preview && len(spec.InfoBytes) > 0
	cfg.DisablePEX = cfg.NoDHT
	cfg.DisableTrackers = preview && len(spec.InfoBytes) > 0
	cfg.DisableWebseeds = private || preview
	cfg.DisableWebtorrent = true
	spec.DisallowDataUpload = true
	spec.DisallowDataDownload = true
	cl, err := torrent.NewClient(cfg)
	if err != nil {
		return errors.New("无法启动 BT 下载，请检查目录权限和网络")
	}
	defer cl.Close()
	t, _, err := cl.AddTorrentSpec(spec)
	if err != nil {
		return errors.New("种子信息无效或文件路径冲突")
	}
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-time.After(3 * time.Minute):
		return errors.New("三分钟内没有收到种子信息，请检查网络或更换资源")
	case <-t.GotInfo():
	}
	if flag := t.Info().Private; flag != nil && *flag && !private {
		return errors.New("私有种子请使用原始 .torrent 文件")
	}
	files := t.Files()
	if preview {
		var entries []entry
		for i, f := range files {
			if f.Length() > 0 {
				entries = append(entries, entry{i, f.Path(), f.Length()})
			}
		}
		if len(entries) == 0 {
			return errors.New("种子中没有可下载文件")
		}
		emit(event{Event: "torrent.files", Files: entries})
		return nil
	}
	var total, done atomic.Int64
	selected := map[int]*torrent.File{}
	for _, i := range j.Files {
		if i < 0 || i >= len(files) || selected[i] != nil {
			return errors.New("种子已更改，请重新选择文件")
		}
		selected[i] = files[i]
		total.Add(files[i].Length())
	}
	if total.Load() == 0 {
		return errors.New("请先选择文件")
	}
	if err = t.VerifyDataContext(ctx); err != nil {
		return errors.New("分块校验失败，请检查下载目录")
	}
	for _, f := range selected {
		f.Download()
	}
	t.AllowDataDownload()
	defer monitor(ctx, &done, &total, emit)()
	for {
		var n int64
		all := true
		for _, f := range selected {
			completed := f.BytesCompleted()
			n += completed
			if completed != f.Length() {
				all = false
				continue
			}
			for p := f.BeginPieceIndex(); p < f.EndPieceIndex(); p++ {
				state := t.PieceState(p)
				if !state.Complete || state.Checking || state.Marking {
					all = false
					break
				}
			}
		}
		done.Store(n)
		if all {
			return nil
		}
		if err := wait(ctx, 250*time.Millisecond); err != nil {
			return err
		}
	}
}
