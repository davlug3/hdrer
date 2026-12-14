#!/usr/bin/env python3
"""Local-only browser front end for the experimental automatic pipeline."""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import html
import json
from pathlib import Path
import secrets
import subprocess
import sys
import threading
import urllib.parse

PAGE="""<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>HDRer</title><style>
*{box-sizing:border-box}body{font:16px system-ui;background:#141719;color:#eef2f3;margin:0}
main{max-width:780px;margin:auto;padding:24px}section{background:#22272b;border:1px solid #394147;border-radius:14px;padding:20px;margin:16px 0}
h1{font-size:30px}h2{font-size:20px}label{display:block;margin:14px 0 5px}input,select,button{font:inherit;padding:12px;border-radius:8px}input,select{width:100%;color:inherit;background:#15191b;border:1px solid #646c72}button{background:#b6e5ce;border:0;color:#14251e;font-weight:700;margin-top:16px}
p,small{color:#c1cbd0;line-height:1.5}pre{white-space:pre-wrap;overflow-wrap:anywhere;max-height:40vh;overflow:auto}img{width:100%;border-radius:8px}a{color:#b6e5ce}
</style><main><h1>HDRer</h1><p>Offline handheld HDR panorama · experimental engine</p>
<section><h2>Import photos</h2><form method="post" action="start">
<label for="folder">Photo folder (Termux path)</label><input id="folder" name="folder" required placeholder="/data/data/com.termux/files/home/storage/shared/DCIM/Brackets">
<label for="mp">Maximum output megapixels</label><input id="mp" name="mp" type="number" value="12" min="1" max="200">
<label for="projection">Projection</label><select id="projection" name="projection"><option value="planar">Planar (experimental)</option><option value="cylindrical">Cylindrical</option><option value="spherical">Spherical (partial panorama)</option></select>
<label for="quality">Blending quality</label><select id="quality" name="quality"><option value="best">Multiband + graph-cut + local refinement</option><option value="fast">Feather blending (lower resource use)</option></select>
<small>Completed angle merges are cached for reuse. Lens calibration is available via the CLI.</small>
<br><small>Limit is not a guarantee of peak RAM. EXIF and fixed camera/ISO/aperture required. Originals are never modified.</small>
<br><button type="submit">Analyze and render</button></form></section>
<section><h2>Processing jobs</h2><div id="jobs" aria-live="polite">Loading…</div></section>
<script>
async function refresh(){try{let res=await fetch('jobs',{cache:'no-store'});let data=await res.json();let root=document.getElementById('jobs');root.replaceChildren();if(!data.length){root.textContent='No jobs yet.';return;}
for(let j of data){let div=document.createElement('section');let heading=document.createElement('h2');heading.textContent=j.id+' · '+j.status;div.append(heading);let log=document.createElement('pre');log.textContent=j.log;div.append(log);if(j.preview){let im=document.createElement('img');im.src='preview/'+j.id;im.alt='Tone-mapped panorama preview';div.append(im);}if(j.report){let a=document.createElement('a');a.href='report/'+j.id;a.textContent='View diagnostic report';div.append(a);}root.append(div);}}catch(e){document.getElementById('jobs').textContent='Unable to read job status.';}}
refresh();setInterval(refresh,2000);
</script></main></html>"""


def serve(root, port):
    root=Path(root).resolve()
    root.mkdir(parents=True,exist_ok=True)
    token=secrets.token_urlsafe(24)
    prefix="/"+token+"/"
    jobs={}
    lock=threading.Lock()
    script=Path(__file__).resolve().with_name("auto.py")

    class Handler(BaseHTTPRequestHandler):
        def log_message(self,fmt,*args):
            # Keep the session token out of request logs.
            pass

        def send(self,status,data,content_type):
            if isinstance(data,str):
                data=data.encode()
            self.send_response(status)
            self.send_header("Content-Type",content_type)
            self.send_header("Content-Length",str(len(data)))
            self.send_header("Cache-Control","no-store")
            self.send_header("Referrer-Policy","no-referrer")
            self.send_header("X-Content-Type-Options","nosniff")
            self.send_header("Content-Security-Policy","default-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; frame-ancestors 'none'; form-action 'self'; base-uri 'none'")
            self.end_headers()
            self.wfile.write(data)

        def route(self):
            if self.headers.get("Host")!=f"127.0.0.1:{port}":
                return None
            path=urllib.parse.urlsplit(self.path).path
            return path[len(prefix):] if path.startswith(prefix) else None

        def do_GET(self):
            route=self.route()
            if route=="":
                return self.send(200,PAGE,"text/html; charset=utf-8")
            if route=="jobs":
                with lock:
                    result=[]
                    for job_id,job in reversed(list(jobs.items())):
                        code=job["process"].poll()
                        d=job["dir"]
                        log=d/"render.log"
                        with log.open("rb") as f:
                            f.seek(max(0,log.stat().st_size-8192))
                            content=f.read().decode(errors="replace")
                        result.append({"id":job_id,"status":"running" if code is None else
                                       "completed" if code==0 else "failed",
                                       "log":content,"preview":(d/"preview.png").is_file() and code==0,
                                       "report":(d/"report.json").is_file() and code is not None})
                return self.send(200,json.dumps(result),"application/json")
            if route and route.startswith(("preview/","report/")):
                kind,job_id=route.split("/",1)
                with lock:
                    job=jobs.get(job_id)
                if job and job["process"].poll() is not None:
                    path=job["dir"]/("preview.png" if kind=="preview" else "report.json")
                    if path.is_file():
                        # Stream large previews without reading the whole file into RAM.
                        self.send_response(200)
                        self.send_header("Content-Type","image/png" if kind=="preview" else "application/json")
                        self.send_header("Content-Length",str(path.stat().st_size))
                        self.send_header("Cache-Control","no-store")
                        self.send_header("X-Content-Type-Options","nosniff")
                        self.send_header("Referrer-Policy","no-referrer")
                        self.end_headers()
                        with path.open("rb") as f:
                            import shutil
                            shutil.copyfileobj(f,self.wfile)
                        return
            self.send(404,"Not found","text/plain")

        def do_POST(self):
            if self.route()!="start" or self.headers.get("Origin")!=f"http://127.0.0.1:{port}":
                return self.send(403,"Forbidden","text/plain")
            try:
                size=int(self.headers.get("Content-Length","0"))
                if not 0<size<=8192:
                    raise ValueError("Invalid request size")
                fields=urllib.parse.parse_qs(self.rfile.read(size).decode(),strict_parsing=True)
                source=Path(fields["folder"][0]).expanduser().resolve()
                mp=int(fields["mp"][0])
                projection=fields["projection"][0]
                quality=fields["quality"][0]
                if quality not in ("best","fast"):
                    raise ValueError("Invalid quality")
                if projection not in ("planar","spherical","cylindrical"):
                    raise ValueError("Invalid projection")
                if not source.is_dir() or not 1<=mp<=200:
                    raise ValueError("Invalid folder or pixel limit")
                with lock:
                    if any(j["process"].poll() is None for j in jobs.values()):
                        raise ValueError("Only one render job at a time")
                    job_id=secrets.token_hex(6)
                    d=root/job_id
                    d.mkdir()
                    with (d/"render.log").open("wb") as log:
                        process=subprocess.Popen([sys.executable,str(script),str(source),
                            "-o",str(d/"panorama.hdr"),"--report",str(d/"report.json"),
                            "--preview",str(d/"preview.png"),"--max-mp",str(mp),
                            "--projection",projection,"--checkpoint-dir",str(root/"checkpoints")]
                            + (["--blend","multiband","--seam","graphcut","--local-refine"] if quality=="best" else []),
                            stdout=log,stderr=subprocess.STDOUT)
                    jobs[job_id]={"process":process,"dir":d}
                self.send_response(303)
                self.send_header("Location",prefix)
                self.end_headers()
            except (OSError,ValueError,KeyError,IndexError) as exc:
                self.send(400,str(exc),"text/plain")

    server=ThreadingHTTPServer(("127.0.0.1",port),Handler)
    print(f"Open http://127.0.0.1:{port}{prefix}",flush=True)
    print(f"Outputs: {root}",flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()
        with lock:
            for job in jobs.values():
                if job["process"].poll() is None:
                    job["process"].terminate()


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--workspace",default="hdrer-jobs")
    p.add_argument("--port",type=int,default=8765)
    a=p.parse_args()
    if not 1024<=a.port<=65535:
        p.error("Port must be 1024–65535")
    serve(a.workspace,a.port)
