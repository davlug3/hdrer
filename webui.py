#!/usr/bin/env python3
"""Private localhost HDRer studio. One processing task at a time."""
import argparse
import errno
import fcntl
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from http.cookies import SimpleCookie, CookieError
import json
import mimetypes
import os
from pathlib import Path
import re
import secrets
import shutil
import signal
import subprocess
import sys
import threading
import time
import urllib.parse
import workflows
import resources
import performance
import focal_calibration
import project_cleanup

BASE=Path(__file__).resolve().parent
EXT={".jpg",".jpeg",".png",".dng",".cr2",".cr3",".nef",".arw",".raf",".orf",".rw2",".pef"}
ENCODED={".jpg",".jpeg",".png"}
RAW=EXT-ENCODED


def photo_mode(paths):
    kinds={("jpeg" if p.suffix.lower() in ENCODED else "raw" if p.suffix.lower() in RAW else "unsupported") for p in paths}
    if not kinds:return None
    return next(iter(kinds)) if kinds in ({"jpeg"},{"raw"}) else "mixed"
MAX_FILE=256*1024**2
MAX_FILES=250
import manual_state
MANUAL_STAGES=manual_state.STAGES


def worker_environment():
    """Native Termux linker path must be present before worker Python starts."""
    env=os.environ.copy()
    prefix=env.get("PREFIX")
    if prefix and (Path(prefix)/"bin/pkg").is_file() and (Path(prefix)/"lib").is_dir():
        lib=str(Path(prefix)/"lib")
        paths=[p for p in env.get("LD_LIBRARY_PATH","").split(":") if p and p!=lib]
        env["LD_LIBRARY_PATH"]=":".join([lib,*paths])
    return env


def save_json(path,data):
    tmp=path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data,allow_nan=False))
    os.replace(tmp,path)


def read_json(path):
    return json.loads(path.read_text())


def project_path(root,pid):
    if not re.fullmatch(r"[0-9a-f]{16}",pid):
        raise ValueError("Invalid project")
    path=root/pid
    if path.is_symlink() or not path.is_dir() or not (path/"state.json").is_file():
        raise ValueError("Unknown project")
    return path


def validate_settings(data):
    mode=data.get("mode","jpeg")
    projection=data.get("projection","auto")
    workflow=data.get("workflow","auto")
    purpose=data.get("stack_purpose","noise_reduce" if workflow=="denoise" else "auto")
    if workflow=="denoise":workflow="stack_merge"
    if purpose not in ("auto","noise_reduce","remove_people","clean_plate"):raise ValueError("Invalid stack purpose")
    quality=data.get("quality","best")
    profile=data.get("performance","adaptive")
    if profile not in performance.MODES:raise ValueError("Invalid performance profile")
    mp=data.get("mp",0)
    diagnostic_angle=data.get("diagnostic_angle",0)
    if type(diagnostic_angle) is not int or not 0<=diagnostic_angle<=MAX_FILES:
        raise ValueError("Diagnostic angle must be 0 (off) or a reviewed angle number")
    if mode not in ("jpeg","raw") or projection not in ("auto","planar","cylindrical","spherical") or workflow not in workflows.WORKFLOWS or quality not in ("best","fast"):
        raise ValueError("Invalid processing settings")
    if type(mp) is not int or not 0<=mp<=200:
        raise ValueError("Output limit must be 0 (automatic) or 1–200 MP")
    return {"mode":mode,"workflow":workflow,"stack_purpose":purpose,"projection":projection,"quality":quality,"mp":mp,
            "crop":data.get("crop",True) is not False,"diagnostic_angle":diagnostic_angle,
            "partial":data.get("partial") is True,
            "fit_output":data.get("fit_output") is True,"performance":profile,
            "focal":focal_calibration.validate(data.get("focal"))}


def prompt_browser(url):
    """Open the selected localhost URL after Enter, without blocking the server."""
    try:
        input("Press Enter to open the browser (Ctrl+C to stop)... ")
    except (EOFError, OSError):
        return
    try:
        opener=shutil.which("termux-open-url")
        if opener:
            subprocess.run([opener,url],check=True,timeout=15)
        else:
            import webbrowser
            if not webbrowser.open(url):
                raise RuntimeError("No browser launcher available")
        print("Browser launch requested. Keep this terminal running.",flush=True)
    except (OSError,subprocess.SubprocessError,RuntimeError) as exc:
        print(f"Could not launch browser: {exc}. Open {url} manually.",flush=True)


def serve(root,port):
    root=Path(root).resolve();root.mkdir(parents=True,exist_ok=True)
    with (root/".studio.lock").open("a+b") as lease:
        try:
            fcntl.flock(lease,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise ValueError("This workspace is already in use by another Studio server or worker. Stop it first, or use --workspace with a different directory.") from exc
        _serve(root,port,lease.fileno())


def _serve(root,port,lease_fd):
    session_token=secrets.token_urlsafe(32)
    cookie_name=f"hdrer_session_{port}"
    origin=f"http://127.0.0.1:{port}"
    lock=threading.RLock()
    jobs={}
    resource_monitor=resources.Monitor()

    def state(path):
        s=read_json(path/"state.json")
        if "workflow" not in s["settings"]:
            s["settings"]["workflow"]="hdr_stitch" if s.get("attempt") else "auto"
        s["settings"]=validate_settings(s["settings"])
        job=jobs.get(path.name)
        if job is not None:
            code=job["proc"].poll()
            if code is not None:
                task=job["task"]
                s["status"]="cancelled" if job.get("cancelled") else "failed" if code else {
                    "analyze":"review","render":"result","export":"result"}[task]
                if code==0 and task=="render" and job.get("manual_stage"):
                    s["status"]="result" if job["manual_stage"]=="preview" else "staged"
                if code==0 and task=="analyze":
                    s["review"]=None
                if code==0 and task=="export" and job.get("preview_file"):
                    s["preview_file"]=job["preview_file"]
                s["last_task"]=task
                s["exit_code"]=code
                s["task_finished_at"]=time.time()
                save_json(path/"state.json",s)
                jobs.pop(path.name,None)
        elif s["status"] in ("analyzing","rendering","exporting"):
            s["status"]="interrupted"
            s["task_finished_at"]=time.time()
            save_json(path/"state.json",s)
        return s

    def busy():
        for pid in list(jobs):
            state(root/pid)
        return bool(jobs)

    def start(path,s,task,cmd):
        if busy():raise ValueError("Another task is running")
        progress_file=path/"task-progress.json"
        progress_file.unlink(missing_ok=True)
        progress_file.with_suffix(".tmp").unlink(missing_ok=True)
        previews=path/"live-preview"
        previews.mkdir(exist_ok=True)
        for file in previews.iterdir():
            if file.is_file():file.unlink()
        env=worker_environment()
        env["HDRER_LIVE_PREVIEW_DIR"]=str(previews)
        env["HDRER_PROGRESS_FILE"]=str(progress_file)
        env["HDRER_ANALYSIS_FILE"]=str(path/"analysis.json")
        env["PYTHONUNBUFFERED"]="1"
        env["HDRER_PERFORMANCE"]=s["settings"]["performance"]
        env["HDRER_TASK"]=task
        env["HDRER_WORKFLOW"]=s.get("resolved_workflow") or s["settings"]["workflow"]
        env["HDRER_MODE"]=s["settings"]["mode"]
        env.pop("HDRER_FOCAL_RATIO",None)
        env.pop("HDRER_FOCAL_SOURCE",None)
        focal=s["settings"]["focal"]
        if task=="render" and focal["source"]!="auto" and s["settings"]["projection"]!="planar":
            env["HDRER_FOCAL_RATIO"]=str(focal["ratio"])
            env["HDRER_FOCAL_SOURCE"]=focal["source"]
        # Keep numerical libraries from multiplying the OpenCV/worker pool.
        for name in ("OPENBLAS_NUM_THREADS","OMP_NUM_THREADS","MKL_NUM_THREADS","NUMEXPR_NUM_THREADS"):
            env[name]="1"
        # Fit is an explicit output-stage choice, never an implicit fallback.
        env.pop("HDRER_FIT_OUTPUT",None)
        if task=="render" and s["settings"].get("fit_output") and s["settings"]["mode"]=="jpeg" and s["settings"]["projection"]=="planar" and s.get("resolved_workflow")=="hdr_stitch":
            env["HDRER_FIT_OUTPUT"]="1"
        with (path/"task.log").open("wb") as log:
            proc=subprocess.Popen([sys.executable,*map(str,cmd)],stdout=log,
                                  stderr=subprocess.STDOUT,start_new_session=True,env=env,pass_fds=(lease_fd,))
        s["task_started_at"]=time.time()
        s.pop("task_finished_at",None)
        s.pop("exit_code",None)
        jobs[path.name]={"proc":proc,"task":task}
        s["status"]={"analyze":"analyzing","render":"rendering","export":"exporting"}[task]
        s["last_task"]=task
        save_json(path/"state.json",s)

    def describe(path):
        s=state(path)
        a=path/"analysis.json"
        log=path/"task.log"
        tail=""
        if log.exists():
            with log.open("rb") as f:
                f.seek(max(0,log.stat().st_size-16000));tail=f.read().decode(errors="replace")
        report=read_json(a) if a.exists() and s["status"]!="analyzing" else None
        if report:
            report=dict(report)
            report["images"]=[Path(p).name for p in report["images"]]
            report["metadata"]=[{"sha256":r["sha256"],"exposure":r["exposure"],"tags":r["tags"]} for r in report["metadata"]]
            report.pop("pairs",None)
            report["suggestion"]=workflows.infer(report,s.get("review")) if s["settings"]["mode"]=="jpeg" else {"workflow":None,"reason":"RAW grouping occurs during rendering"}
        attempt=s.get("attempt")
        out=path/"renders"/attempt if attempt else None
        artifacts=[]
        if out and out.is_dir() and s["status"] not in ("rendering","exporting"):
            artifacts=[p.name for p in sorted(out.iterdir()) if p.is_file() and re.fullmatch(r"(panorama\.hdr|stitched\.png|preview\.png|report\.json|geometry-spherical\.json|panorama\.hdr\.json|export-[0-9a-f]{8}\.(hdr|exr|png|tiff|jpg))",p.name)]
        telemetry={}
        try:
            telemetry=read_json(path/"task-progress.json")
        except (OSError,ValueError):
            pass
        task_active=s["status"] in ("analyzing","rendering","exporting")
        if s.get("task_started_at") is not None:
            telemetry["elapsed_seconds"]=max(0,round((time.time() if task_active else s.get("task_finished_at",time.time()))-s["task_started_at"],1))
        if telemetry.get("updated_at") is not None:
            telemetry["update_age_seconds"]=max(0,round(time.time()-telemetry["updated_at"],1))
        if not task_active and s.get("exit_code")==0 and s["status"] in ("review","result","staged"):
            telemetry["overall"]=100
        telemetry["cancel_requested"]=bool(jobs.get(path.name,{}).get("cancelled"))
        try:
            visual=read_json(path/"live-preview/current.json")
            if not re.fullmatch(r"live-[0-9a-f]{16}\.jpg",visual.get("file","")):
                visual=None
        except (OSError,ValueError,TypeError):
            visual=None
        worker=jobs.get(path.name)
        usage=resource_monitor.sample(path,worker["proc"].pid if worker else None)
        manual=None
        if out and (out/"manual-config.json").is_file():
            complete=manual_state.completed(out)
            config=read_json(out/"manual-config.json")
            manual={"completed":complete,"next":next((step for step in MANUAL_STAGES if step not in complete),None),
                    "running":jobs.get(path.name,{}).get("manual_stage"),"response_method":config.get("response_method","calibrated")}
        inputs=list((path/"input").iterdir())
        return {**s,"id":path.name,"count":len(inputs),"import_mode":photo_mode(inputs),
                "analysis":report,"log":tail,"artifacts":artifacts,"progress":telemetry,"resources":usage,"live_preview":visual,
                "manual_pipeline":manual,"diagnostics_available":bool(out and not task_active and (out/"diagnostics/manifest.json").is_file())}

    class Handler(BaseHTTPRequestHandler):
        def log_message(self,*args):pass
        def route(self):
            if self.headers.get("Host")!=f"127.0.0.1:{port}":return None
            if self.headers.get("Sec-Fetch-Site") in ("cross-site","same-site"):return None
            if self.headers.get("Origin") not in (None,origin):return None
            p=urllib.parse.urlsplit(self.path).path
            return p[1:] if p.startswith("/") else None
        def authorized(self):
            try:
                cookie=SimpleCookie(self.headers.get("Cookie",""))
                return cookie_name in cookie and secrets.compare_digest(cookie[cookie_name].value,session_token)
            except (CookieError,TypeError,ValueError):
                return False
        def response_headers(self,status,kind,size):
            self.send_response(status);self.send_header("Content-Type",kind)
            self.send_header("Content-Length",str(size));self.send_header("Cache-Control","no-store")
            self.send_header("Referrer-Policy","no-referrer");self.send_header("X-Content-Type-Options","nosniff")
            self.send_header("Cross-Origin-Resource-Policy","same-origin")
            if getattr(self,"issue_session",False):
                self.send_header("Set-Cookie",f"{cookie_name}={session_token}; Path=/; HttpOnly; SameSite=Strict")
            self.send_header("Content-Security-Policy","default-src 'self'; style-src 'self' 'unsafe-inline'; script-src 'self'; frame-ancestors 'none'; base-uri 'none'")
        def send(self,status,data):
            data=json.dumps(data,allow_nan=False).encode()
            self.response_headers(status,"application/json",len(data));self.end_headers();self.wfile.write(data)
        def file(self,path,attachment=False):
            if not path.is_file():return self.send(404,{"error":"File not found"})
            self.response_headers(200,mimetypes.guess_type(path.name)[0] or "application/octet-stream",path.stat().st_size)
            if attachment:self.send_header("Content-Disposition",'attachment; filename="'+path.name+'"')
            self.end_headers()
            with path.open("rb") as f:shutil.copyfileobj(f,self.wfile)
        def body(self,limit=1024*1024):
            n=int(self.headers.get("Content-Length","0"))
            if n<0 or n>limit:raise ValueError("Request too large")
            return self.rfile.read(n)
        def do_GET(self):
            route=self.route()
            if route=="":
                self.issue_session=True
                return self.file(BASE/"ui/index.html")
            if route in ("studio.js","studio.css","fonts/PlusJakartaSans.ttf","fonts/DMSans.ttf","fonts/FiraCode.ttf"):
                return self.file(BASE/"ui"/route)
            if route and route.startswith("api/") and not self.authorized():
                return self.send(403,{"error":"Open the Studio home page to start a local session"})
            try:
                with lock:
                    if route=="api/projects":
                        return self.send(200,[{"id":p.name,**state(p)} for p in sorted(root.iterdir(),reverse=True)
                            if p.is_dir() and re.fullmatch(r"[0-9a-f]{16}",p.name) and (p/"state.json").exists()])
                    if not route or not route.startswith("api/"):return self.send(404,{"error":"Not found"})
                    parts=route.split("/")
                    p=project_path(root,parts[1])
                    if len(parts)==2:return self.send(200,describe(p))
                    if len(parts)==4 and parts[2]=="thumb" and re.fullmatch(r"[0-9]+",parts[3]):
                        file=p/"thumbs"/(parts[3]+".jpg");attachment=False
                    elif len(parts)==4 and parts[2]=="live-preview" and re.fullmatch(r"live-[0-9a-f]{16}\.jpg",parts[3]):
                        file=p/"live-preview"/parts[3];attachment=False
                    elif len(parts)==4 and parts[2]=="diagnostics":
                        name=parts[3]
                        if name!="manifest.json" and not re.fullmatch(r"(?:reference|source-[0-9]+|aligned-[0-9]+|merged|srgb|panorama-linear|panorama-tone|final-preview)-(?:top-left|top-center|top-right|middle-left|center|middle-right|bottom-left|bottom-center|bottom-right)\.png",name):
                            raise ValueError("Unknown diagnostic file")
                        current=state(p)
                        attempt=current.get("attempt")
                        if not isinstance(attempt,str) or not re.fullmatch(r"[0-9a-f]{16}",attempt) or current["status"] in ("rendering","analyzing","exporting"):
                            raise ValueError("Diagnostics are available after processing stops")
                        directory=p/"renders"/attempt/"diagnostics"
                        file=directory/name;attachment=False
                        if directory.is_symlink() or file.is_symlink():raise ValueError("Invalid diagnostic path")
                    elif len(parts)==4 and parts[2] in ("file","download"):
                        info=describe(p)
                        if parts[3] not in info["artifacts"]:raise ValueError("Unknown result file")
                        file=p/"renders"/info["attempt"]/parts[3];attachment=parts[2]=="download"
                    else:return self.send(404,{"error":"Not found"})
                return self.file(file,attachment)
            except (ValueError,OSError,KeyError,IndexError) as exc:self.send(400,{"error":str(exc)})
        def do_POST(self):
            route=self.route()
            if not route or self.headers.get("Origin")!=origin or not self.authorized():
                return self.send(403,{"error":"Forbidden"})
            try:
                with lock:
                    if route=="api/projects":
                        data=json.loads(self.body() or b"{}")
                        pid=secrets.token_hex(8);p=root/pid;p.mkdir();(p/"input").mkdir()
                        s={"name":str(data.get("name","Untitled panorama"))[:100],"status":"import",
                           "settings":validate_settings({}),"attempt":None}
                        save_json(p/"state.json",s)
                        return self.send(201,{"id":pid,**s})
                    parts=route.split("/")
                    if len(parts)!=3 or parts[0]!="api":raise ValueError("Invalid action")
                    p=project_path(root,parts[1]);s=state(p);action=parts[2]
                    if action=="upload":
                        if s["status"]!="import":raise ValueError("Import is locked after analysis; create a new project to add photos")
                        filename=Path(urllib.parse.unquote(self.headers.get("X-Filename",""))).name
                        ext=Path(filename).suffix.lower()
                        if ext not in EXT:raise ValueError("Unsupported photo type")
                        inputs=list((p/"input").iterdir())
                        existing_mode=photo_mode(inputs)
                        file_mode="jpeg" if ext in ENCODED else "raw"
                        requested_mode=self.headers.get("X-Photo-Type") or existing_mode or file_mode
                        if requested_mode not in ("jpeg","raw"):
                            raise ValueError("Choose JPEG / PNG or Camera RAW before importing")
                        if file_mode!=requested_mode:
                            raise ValueError("This file does not match the selected photo type")
                        if existing_mode is not None and existing_mode!=requested_mode:
                            raise ValueError("Imported photos use a different type. Create a new project for another photo type.")
                        count=len(inputs)
                        if count>=MAX_FILES:raise ValueError("Maximum 250 files per project")
                        n=int(self.headers.get("Content-Length","0"))
                        if not 0<n<=MAX_FILE or shutil.disk_usage(p).free<n+32*1024**2:raise ValueError("File too large or insufficient disk")
                        dst=p/"input"/(f"{count:04d}-"+secrets.token_hex(3)+ext)
                        try:
                            with dst.open("xb") as f:
                                remaining=n
                                while remaining:
                                    chunk=self.rfile.read(min(1024*1024,remaining))
                                    if not chunk:raise ValueError("Incomplete upload")
                                    f.write(chunk);remaining-=len(chunk)
                            names=s.setdefault("names",{});names[dst.name]=filename[:240]
                            s["settings"]["mode"]=requested_mode
                            save_json(p/"state.json",s)
                        except Exception:
                            dst.unlink(missing_ok=True);raise
                        return self.send(200,{"count":count+1,"import_mode":requested_mode})
                    data=json.loads(self.body() or b"{}")
                    if action=="cancel":
                        job=jobs.get(p.name)
                        if job:
                            job["cancelled"]=True
                            try:os.killpg(job["proc"].pid,signal.SIGTERM)
                            except ProcessLookupError:pass
                        return self.send(200,{"status":"cancelling"})
                    if p.name in jobs:raise ValueError("Project is busy")
                    if action=="cleanup":
                        if busy():raise ValueError("Stop active processing before cleaning project storage")
                        if data.get("confirmed") is not True:
                            raise ValueError("Confirm storage cleanup first")
                        mode=data.get("mode")
                        if mode not in ("cache","restart"):
                            raise ValueError("Invalid cleanup mode")
                        # Persist reset state before removing generated data. A
                        # failed deletion can be retried without losing originals.
                        if mode=="restart":
                            settings=validate_settings({"mode":s["settings"]["mode"],
                                "focal":s["settings"]["focal"],"performance":s["settings"]["performance"]})
                            s={"name":s["name"],"names":s.get("names",{}),"status":"import",
                               "settings":settings,"attempt":None}
                            save_json(p/"state.json",s)
                        released=project_cleanup.clean(p,s,mode)
                        resource_monitor.storage.pop(p,None)
                        return self.send(200,{**describe(p),"cleanup":{"mode":mode,"released_bytes":released}})
                    if action=="save-focal":
                        focal=focal_calibration.validate(data.get("focal"))
                        s["settings"]["focal"]=focal
                        save_json(p/"state.json",s)
                        return self.send(200,{"focal":focal})
                    if action=="calibrate-focal":
                        result=focal_calibration.fit(data.get("object_mm"),data.get("samples"),data.get("distance_mode","absolute"))
                        return self.send(200,result)
                    if action=="analyze":
                        if busy():raise ValueError("Another task is running")
                        settings=validate_settings(data);s["settings"]=settings
                        inputs=list((p/"input").iterdir())
                        if not inputs:raise ValueError("Import photos first")
                        if photo_mode(inputs)!=settings["mode"]:
                            raise ValueError("Imported files must match the selected photo type. For legacy mixed imports, create a new project and select the same photos with the desired type filter.")
                        (p/"analysis.json").unlink(missing_ok=True)
                        start(p,s,"analyze",[BASE/"studio_worker.py","analyze",p/"input",p,settings["mode"]])
                    elif action=="review":
                        if s["settings"]["mode"]!="jpeg":raise ValueError("RAW grouping is automatic only")
                        if not (p/"analysis.json").is_file():raise ValueError("Analyze photos first")
                        import review
                        report=read_json(p/"analysis.json")
                        payload={"hashes":[r["sha256"] for r in report["metadata"]],"groups":data.get("groups")}
                        review.apply(report,payload)
                        save_json(p/"review.json",payload);s["review"]=payload["groups"];save_json(p/"state.json",s)
                    elif action in ("manual-next","manual-rerun"):
                        if busy():raise ValueError("Another task is running")
                        attempt=s.get("attempt")
                        if not attempt or not re.fullmatch(r"[0-9a-f]{16}",attempt):raise ValueError("Start manual processing first")
                        if data.get("attempt")!=attempt:raise ValueError("The selected attempt changed; refresh the page")
                        out=p/"renders"/attempt
                        config=read_json(out/"manual-config.json")
                        if config["settings"]!=s["settings"]:raise ValueError("Settings changed; start a new manual render")
                        step=data.get("stage")
                        complete=manual_state.completed(out)
                        expected=next((x for x in MANUAL_STAGES if x not in complete),None)
                        if step not in MANUAL_STAGES:raise ValueError("Unknown manual stage")
                        rerun=action=="manual-rerun"
                        if rerun:
                            if step not in complete:raise ValueError("Only a completed stage can be rerun")
                            if data.get("confirmed") is not True:raise ValueError("Confirm downstream invalidation first")
                        elif step!=expected:raise ValueError(f"Run {expected or 'no further stages'} next")
                        if step=="merge":
                            method=data.get("response_method",config.get("response_method","calibrated"))
                            if method not in manual_state.RESPONSES:raise ValueError("Invalid camera response method")
                            config["response_method"]=method
                        if rerun:
                            s["status"]="staged"
                            s["preview_file"]=None
                            save_json(p/"state.json",s)
                        # Remove incomplete output from failed attempts, too.
                        manual_state.invalidate(out,step)
                        save_json(out/"manual-config.json",config)
                        resource_monitor.storage.pop(p,None)
                        start(p,s,"render",[BASE/"manual_hdr.py",p,out,step])
                        jobs[p.name]["manual_stage"]=step
                    elif action=="render":
                        if busy():raise ValueError("Another task is running")
                        if not (p/"analysis.json").exists():raise ValueError("Analyze photos first")
                        settings=validate_settings(data)
                        if settings["mode"]!=s["settings"]["mode"]:raise ValueError("Analyze again to change input mode")
                        report=read_json(p/"analysis.json")
                        # Validate the reviewed grouping and requested workflow together.
                        # Never infer a workflow from stale state while accepting new groups.
                        payload=None
                        groups=s.get("review")
                        if settings["mode"]=="jpeg" and "groups" in data:
                            import review
                            payload={"hashes":data.get("hashes"),"groups":data["groups"]}
                            review.apply(report,payload)
                            groups=report["groups"]
                            payload["groups"]=groups
                        chosen=workflows.choose(settings["workflow"],settings["mode"],report,groups)
                        if data.get("manual") is True and (settings["mode"]!="jpeg" or chosen not in ("hdr_merge","hdr_stitch")):
                            raise ValueError("Manual stages currently support JPEG/PNG HDR only")
                        if payload is not None:
                            save_json(p/"review.json",payload)
                            s["review"]=groups
                        if settings["diagnostic_angle"]:
                            if settings["mode"]!="jpeg" or chosen not in ("hdr_merge","hdr_stitch"):
                                raise ValueError("Diagnostic capture currently supports JPEG/PNG HDR only")
                            if settings["diagnostic_angle"]>len(groups if groups is not None else report["groups"]):
                                raise ValueError("Select an existing reviewed angle for diagnostics")
                        s["settings"]=settings
                        s["resolved_workflow"]=chosen
                        projection=settings["projection"]
                        if chosen=="hdr_merge":projection="planar"
                        elif projection=="auto":projection="planar" if chosen in ("photo_stitch","stack_merge") else "spherical"
                        attempt=secrets.token_hex(8);out=p/"renders"/attempt;out.mkdir(parents=True)
                        s["attempt"]=attempt
                        s["preview_file"]=None
                        is_sdr=chosen in ("photo_stitch","stack_merge")
                        s["master"]="stitched.png" if is_sdr else "panorama.hdr"
                        if data.get("manual") is True:
                            save_json(out/"manual-config.json",{"settings":settings,"workflow":chosen,
                                "review":{"hashes":[r["sha256"] for r in report["metadata"]],
                                          "groups":groups if groups is not None else report["groups"]}})
                            start(p,s,"render",[BASE/"manual_hdr.py",p,out,"register"])
                            jobs[p.name]["manual_stage"]="register"
                            return self.send(200,describe(p))
                        common=[p/"input","-o",out/s["master"],"--max-mp",settings["mp"] or 200]
                        if is_sdr:
                            cmd=[BASE/("stack_auto.py" if chosen=="stack_merge" else "stitch_auto.py"),*common,
                                 "--report",out/"report.json","--preview",out/"preview.png","--quality",settings["quality"]]
                            cmd+=["--projection",projection]
                            if not settings["crop"]:cmd+=["--no-crop"]
                            if chosen=="stack_merge":
                                cmd+=["--input-type",settings["mode"],"--purpose",settings["stack_purpose"]]
                                if settings["mode"]=="jpeg" and s.get("review") is not None:cmd+=["--review",p/"review.json"]
                        elif settings["mode"]=="raw":
                            cmd=[BASE/"raw_auto.py",*common,"--projection",projection,"--preview",out/"preview.png"]
                            if chosen!="raw_auto":cmd+=["--workflow",chosen]
                        else:
                            cmd=[BASE/("studio_hdr.py" if settings["projection"]=="auto" and projection=="spherical" else "auto.py"),*common,"--projection",projection,"--workflow",chosen,
                                 "--report",out/"report.json","--preview",out/"preview.png",
                                 "--checkpoint-dir",p/"checkpoints"]
                            if settings["diagnostic_angle"]:cmd+=["--diagnostic-angle",settings["diagnostic_angle"]]
                            if settings["quality"]=="best":cmd+=["--blend","multiband","--seam","graphcut"]
                            if projection!="planar":cmd+=["--level"]
                            if s.get("review") is not None:cmd+=["--review",p/"review.json"]
                        if not is_sdr and settings["crop"]:cmd+=["--crop"]
                        if settings["partial"]:cmd+=["--allow-partial"]
                        start(p,s,"render",cmd)
                    elif action=="export":
                        if s.get("attempt") and (p/"renders"/s["attempt"]/"manual-config.json").is_file() and not (p/"renders"/s["attempt"]/"manual/preview/done.json").is_file():
                            raise ValueError("Finish the manual preview stage before exporting")
                        if not s.get("attempt"):raise ValueError("Render first")
                        out=p/"renders"/s["attempt"]
                        ext=data.get("format")
                        ev=data.get("ev",0)
                        if ext not in ("hdr","exr","png","tiff","jpg") or type(ev) not in (int,float) or not -4<=ev<=4:
                            raise ValueError("Invalid export settings")
                        master=out/s.get("master","panorama.hdr")
                        if not master.is_file():raise ValueError("No completed master")
                        if master.suffix==".png" and ext in ("hdr","exr"):raise ValueError("SDR output cannot be exported as reconstructed HDR")
                        filename="export-"+secrets.token_hex(4)+"."+ext
                        start(p,s,"export",[BASE/"studio_worker.py","export",master,out/filename,"--ev",ev])
                        if ext=="png" and data.get("preview") is True:
                            jobs[p.name]["preview_file"]=filename
                    else:raise ValueError("Unknown action")
                    return self.send(200,describe(p))
            except (ValueError,OSError,KeyError,IndexError,TypeError) as exc:self.send(400,{"error":str(exc)})

    # Bind directly: a separate availability probe would introduce a race.
    while True:
        try:
            server=ThreadingHTTPServer(("127.0.0.1",port),Handler)
            break
        except OSError as exc:
            if exc.errno!=errno.EADDRINUSE:
                raise
            if port>=65535:
                raise RuntimeError("No available localhost port through 65535") from exc
            print(f"Port {port} is in use; trying {port+1}...",flush=True)
            port+=1
    # All request checks and cookies must use the successfully bound port.
    cookie_name=f"hdrer_session_{port}"
    origin=f"http://127.0.0.1:{port}"
    print(f"Open {origin}/",flush=True)
    if sys.stdin.isatty():
        threading.Thread(target=prompt_browser,args=(origin+"/",),daemon=True).start()
    try:server.serve_forever()
    except KeyboardInterrupt:pass
    finally:
        server.server_close()
        with lock:
            for job in jobs.values():
                if job["proc"].poll() is None:
                    try:os.killpg(job["proc"].pid,signal.SIGTERM)
                    except ProcessLookupError:pass


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("--workspace",default="hdrer-jobs")
    p.add_argument("--port",type=int,default=8765,help="Starting localhost port; increment if occupied")
    a=p.parse_args()
    if not 1024<=a.port<=65535:p.error("Port must be 1024–65535")
    try:
        serve(a.workspace,a.port)
    except ValueError as exc:
        p.exit(1,f"HDRer: {exc}\n")
