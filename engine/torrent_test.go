package main

import (
	"bytes"
	"context"
	"crypto/sha1"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/anacrolix/torrent/bencode"
	"github.com/anacrolix/torrent/metainfo"
)

func TestTorrentSelectionAndResume(t *testing.T) {
	payload := bytes.Repeat([]byte("abcd"), 4096)
	hash := sha1.Sum(payload)
	dir := t.TempDir()
	path := filepath.Join(dir, "example.torrent")
	private := true
	info := metainfo.Info{Name: "sample.bin", Length: int64(len(payload)), Pieces: hash[:], PieceLength: 16384, Private: &private}
	b, e := bencode.Marshal(info)
	if e != nil {
		t.Fatal(e)
	}
	mi := metainfo.MetaInfo{InfoBytes: b}
	file, e := os.Create(path)
	if e != nil {
		t.Fatal(e)
	}
	if e = mi.Write(file); e != nil {
		t.Fatal(e)
	}
	file.Close()
	spec, flag, e := torrentSpec(path)
	if e != nil || !flag || len(spec.Webseeds) != 0 {
		t.Fatal("invalid private torrent")
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	j := job{URL: path, Method: "torrent.list", Destination: filepath.Join(dir, "output")}
	var listing []entry
	if e = runTorrent(ctx, j, func(v event) { listing = v.Files }); e != nil || len(listing) != 1 || listing[0].Size != 16384 {
		t.Fatalf("%v %v", e, listing)
	}
	if _, e = os.Stat(j.Destination); !os.IsNotExist(e) {
		t.Fatal("preview wrote into destination")
	}
	os.Mkdir(j.Destination, 0700)
	target := filepath.Join(j.Destination, "sample.bin")
	os.WriteFile(target, payload, 0600)
	j.Method = "torrent.start"
	j.Files = []int{0}
	if e = runTorrent(ctx, j, func(event) {}); e != nil {
		t.Fatal(e)
	}
	if got, e := os.ReadFile(target); e != nil || !bytes.Equal(got, payload) {
		t.Fatal("bad resume")
	}
}

func TestLocalWebseed(t *testing.T) {
	data := bytes.Repeat([]byte("videograb"), 1024)
	hash := sha1.Sum(data)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.ServeContent(w, r, "sample.bin", time.Time{}, bytes.NewReader(data))
	}))
	defer server.Close()
	dir := t.TempDir()
	info := metainfo.Info{Name: "sample.bin", Length: int64(len(data)), Pieces: hash[:], PieceLength: 16384}
	b, err := bencode.Marshal(info)
	if err != nil {
		t.Fatal(err)
	}
	mi := metainfo.MetaInfo{InfoBytes: b, UrlList: metainfo.UrlList{server.URL + "/sample.bin"}}
	path := filepath.Join(dir, "local.torrent")
	file, err := os.Create(path)
	if err != nil {
		t.Fatal(err)
	}
	if err = mi.Write(file); err != nil {
		t.Fatal(err)
	}
	file.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	j := job{Method: "torrent.start", URL: path, Destination: filepath.Join(dir, "result"), Files: []int{0}}
	if err = runTorrent(ctx, j, func(event) {}); err != nil {
		t.Fatal(err)
	}
	got, err := os.ReadFile(filepath.Join(j.Destination, "sample.bin"))
	if err != nil || !bytes.Equal(data, got) {
		t.Fatal("webseed data mismatch", err)
	}
}
