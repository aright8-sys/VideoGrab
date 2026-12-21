"""Local integration. Run with the path to a built vg-engine."""
import collections, hashlib, http.server, json, os, pathlib, re, subprocess, sys, tempfile, threading, time
data = os.urandom(36*1024*1024+321)
served = collections.Counter()
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def do_GET(self):
        a,b = map(int,re.fullmatch(r"bytes=(\d+)-(\d+)",self.headers["Range"]).groups())
        served[(a,b)]+=1
        self.send_response(206)
        self.send_header("Content-Range", f"bytes {a}-{b}/{len(data)}")
        self.send_header("Content-Length",str(b-a+1))
        self.send_header("ETag",'"1"')
        try:
            self.end_headers()
            for i in range(a,b+1,65536):
                self.wfile.write(data[i:min(i+65536,b+1)])
                time.sleep(.004)
        except (BrokenPipeError, ConnectionResetError): pass  # Worker killed during a response.

server=http.server.ThreadingHTTPServer(("127.0.0.1",0),Handler)
threading.Thread(target=server.serve_forever,daemon=True).start()
with tempfile.TemporaryDirectory() as folder:
    dest=pathlib.Path(folder)/"out.mp4"
    def worker(i):
        p=subprocess.Popen([sys.argv[1]],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
        print(json.dumps(dict(ID=str(i),Method="task.start",URL=f"http://127.0.0.1:{server.server_port}/test",Destination=str(dest))),file=p.stdin,flush=True)
        return p
    p=worker(1)
    for line in p.stdout:
        e=json.loads(line)
        if e["Event"]=="task.progress" and e["Bytes"]>0:
            p.kill()
            break
    assert p.wait()==-9
    saved=json.loads(pathlib.Path(str(dest)+".vgpart.json").read_text())["Complete"]
    assert saved
    p=worker(2)
    events=[json.loads(line) for line in p.stdout]
    assert p.wait()==0 and events[-1]["Event"]=="task.done",events
    assert all(e["ID"]=="2" and e["Bytes"]<=len(data) for e in events)
    for off in map(int,saved):
        assert served[off,min(off+2097152,len(data))-1]==1
    assert dest.read_bytes()==data
    print("kill -9 / resume OK,", len(saved), "blocks reused,",len(data),"bytes verified")
server.shutdown()
