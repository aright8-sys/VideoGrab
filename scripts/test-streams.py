"""Offline HLS / DASH playback and large file smoke checks for packaged binaries."""
import functools, hashlib, http.server, json, os, pathlib, re, subprocess, sys, tempfile, threading
from pathlib import Path
tools = Path(sys.argv[1]).resolve()
ff = tools/'ffmpeg'
yt = tools/'yt-dlp'
engine = tools/'vg-engine'
size = 2*1024**3 + 56789
buffer = bytes(range(256))*8192
class Handler(http.server.SimpleHTTPRequestHandler):
    def log_message(self,*args): pass
    def do_GET(self):
        if self.path != '/large.mp4': return super().do_GET()
        a,b = map(int,re.fullmatch(r"bytes=(\d+)-(\d+)",self.headers["Range"]).groups())
        self.send_response(206)
        self.send_header("Content-Range",f"bytes {a}-{b}/{size}")
        self.send_header("Content-Length",str(b-a+1))
        self.send_header("ETag",'"local"')
        self.end_headers()
        self.wfile.write(buffer[:b-a+1])

with tempfile.TemporaryDirectory() as folder:
    root = Path(folder)
    handler=functools.partial(Handler,directory=folder)
    server=http.server.ThreadingHTTPServer(('127.0.0.1',0),handler)
    threading.Thread(target=server.serve_forever,daemon=True).start()
    base='http://127.0.0.1:%s/'%server.server_port
    def run(*args):
        return subprocess.run(args,cwd=root,check=True,capture_output=True,text=True,timeout=120).stdout
    try:
        run(ff,'-loglevel','error','-f','lavfi','-i','testsrc2=size=640x360:rate=24','-f','lavfi','-i','sine=frequency=330','-t','6','-c:v','libx264','-g','24','-c:a','aac','input.mp4')
        run(ff,'-i','input.mp4','-c','copy','-hls_time','1','-hls_list_size','0','hls.m3u8')
        run(ff,'-i','input.mp4','-c','copy','-seg_duration','1','-f','dash','dash.mpd')
        for source in ['hls.m3u8','dash.mpd']:
            print(run(yt,'--ignore-config','--proxy','','-f','bv*+ba/b','--merge-output-format','mp4','--remux-video','mp4','--no-playlist','--continue','-N','8','--abort-on-unavailable-fragments','--no-simulate','--print','after_move:VG_FILE:%(filepath)s','--ffmpeg-location',str(tools),'-o',source+'.%(ext)s','--',base+source))
            streams=run('ffprobe','-v','error','-show_entries','stream=codec_type','-of','csv=p=0',source+'.mp4')
            assert 'video' in streams and 'audio' in streams
            duration=float(run('ffprobe','-v','error','-show_entries','format=duration','-of','csv=p=0',source+'.mp4'))
            assert 5.9<duration<6.3,duration
            print(source,'verified',duration)
        (root/'en.srt').write_text("1\n00:00:00,250 --> 00:00:02,500\nVideoGrab test\n\n")
        run(ff,'-i','input.mp4','-frames:v','1','thumb.jpg')
        meta={'id':'local','title':'offline','url':base+'input.mp4','ext':'mp4','extractor':'generic',
              'extractor_key':'Generic','webpage_url':base+'input.mp4','thumbnail':base+'thumb.jpg',
              'thumbnails':[{'url':base+'thumb.jpg','ext':'jpg','id':'0'}],
              'subtitles':{'en':[{'url':base+'en.srt','ext':'srt'}]}}
        (root/'info.json').write_text(json.dumps(meta))
        run(yt,'--ignore-config','--proxy','','--load-info-json','info.json','--ffmpeg-location',str(tools),
             '--write-subs','--write-auto-subs','--sub-langs','en.*','--sub-format','srt/vtt/best',
             '--convert-subs','srt','--embed-subs','--write-thumbnail','--convert-thumbnails','jpg',
             '--embed-thumbnail','--remux-video','mp4','-o','export.%(ext)s')
        tracks=json.loads(run('ffprobe','-v','error','-show_streams','-of','json','export.mp4'))['streams']
        assert any(v['codec_name']=='mov_text' for v in tracks),tracks
        assert any(v['disposition']['attached_pic']==1 for v in tracks),tracks
        print("embedded subtitles / cover verified")
        links=root/'links.txt'
        links.write_text(base+'input.mp4\n')
        subprocess.run(['bash','scripts/check-links.sh',str(links)],check=True,env={**os.environ,'VG_PROXY':''})
        if '--large' in sys.argv:
            dest=root/'large.mp4'
            p=subprocess.Popen(['/usr/bin/time','-l',engine],stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
            print(json.dumps(dict(Method='task.start',ID='large',URL=base+'large.mp4',Destination=str(dest))),file=p.stdin,flush=True)
            events=[json.loads(x) for x in p.stdout]
            report=p.stderr.read()
            assert p.wait()==0 and events[-1]['Event']=='task.done',events[-1:]
            rss=int(re.search(r'(\d+)\s+maximum resident set size',report)[1])
            with dest.open('rb') as file:
                for i in range(0,size,len(buffer)):
                    assert file.read(len(buffer))==buffer[:min(len(buffer),size-i)]
            assert dest.stat().st_size==size and rss<300*1024**2,rss
            print('large file verified',size,'bytes, peak RSS',rss,'bytes')
    except subprocess.CalledProcessError as exc:
        print(exc.stderr)
        raise
    finally:
        server.shutdown()
