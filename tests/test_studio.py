import json
import http.cookiejar
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import time
import unittest
import urllib.request
import urllib.error

import cv2 as cv
import numpy as np

import review
import studio_worker
import webui


class StudioTests(unittest.TestCase):
    def test_photo_mode_detection(self):
        self.assertIsNone(webui.photo_mode([]))
        self.assertEqual(webui.photo_mode([Path("A.JPG"),Path("B.png")]),"jpeg")
        self.assertEqual(webui.photo_mode([Path("A.DNG"),Path("B.CR3")]),"raw")
        self.assertEqual(webui.photo_mode([Path("A.JPG"),Path("A.DNG")]),"mixed")

    def test_review_requires_exact_partition_and_hashes(self):
        def report():
            return {"images":["a","b","c"],"metadata":[{"sha256":str(i),"exposure":{"log2_relative_signal_proxy":float(i)}} for i in range(3)],
                    "groups":[[0,1],[2]],"ambiguous":[{}]}
        r=review.apply(report(),{"hashes":["0","1","2"],"groups":[[0],[1,2]]})
        self.assertEqual(r["groups"],[[0],[1,2]])
        self.assertTrue(r["reviewed_groups"])
        for groups in ([[0,1],[1,2]],[[0],[2]],[[True],[1,2]],[[0,1,2],[]]):
            with self.assertRaises(ValueError):
                review.apply(report(),{"hashes":["0","1","2"],"groups":groups})
        with self.assertRaises(ValueError):
            review.apply(report(),{"hashes":["changed","1","2"],"groups":[[0,1,2]]})

    def test_exports_preserve_master(self):
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp);master=p/"master.hdr"
            image=np.full((32,48,3),4.,np.float32)
            self.assertTrue(cv.imwrite(str(master),image))
            before=master.read_bytes()
            studio_worker.export(master,p/"dark.png",-2)
            studio_worker.export(master,p/"bright.png",2)
            a=cv.imread(str(p/"dark.png"),cv.IMREAD_UNCHANGED)
            b=cv.imread(str(p/"bright.png"),cv.IMREAD_UNCHANGED)
            self.assertEqual(a.dtype,np.uint16)
            self.assertGreater(b.mean(),a.mean())
            self.assertEqual(master.read_bytes(),before)

    def test_occupied_port_fallback(self):
        with tempfile.TemporaryDirectory() as tmp, socket.socket() as occupied:
            occupied.bind(("127.0.0.1",0))
            occupied.listen()
            port=occupied.getsockname()[1]
            if port==65535:
                self.skipTest("No higher port available")
            root=Path(tmp)
            with (root/"server.log").open("w+") as log:
                p=subprocess.Popen([sys.executable,str(webui.BASE/"webui.py"),
                    "--port",str(port),"--workspace",str(root/"projects")],
                    stdout=log,stderr=subprocess.STDOUT)
                try:
                    url=""
                    for _ in range(100):
                        log.seek(0);output=log.read()
                        if "Open http://" in output:
                            url=output.split("Open ",1)[1].splitlines()[0];break
                        if p.poll() is not None:break
                        time.sleep(.05)
                    self.assertTrue(url,output)
                    self.assertIn(f"Port {port} is in use; trying {port+1}",output)
                    actual=int(url.rstrip("/").rsplit(":",1)[1])
                    self.assertGreater(actual,port)
                    opener=urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
                    with opener.open(url,timeout=10) as response:
                        self.assertIn(b"HDRer",response.read())
                        self.assertIn(f"hdrer_session_{actual}=",response.headers["Set-Cookie"])
                    request=urllib.request.Request(url+"api/projects",data=b'{"name":"Fallback"}',
                        headers={"Origin":url.rstrip("/"),"Content-Type":"application/json"})
                    with opener.open(request,timeout=10) as response:
                        self.assertEqual(response.status,201)
                finally:
                    p.terminate();p.wait(timeout=10)

    def test_api_import_analyze_review(self):
        with tempfile.TemporaryDirectory() as tmp:
            with socket.socket() as sock:
                sock.bind(("127.0.0.1",0));port=sock.getsockname()[1]
            root=Path(tmp)
            with (root/"server.log").open("w+") as log:
                p=subprocess.Popen([sys.executable,str(webui.BASE/"webui.py"),"--port",str(port),"--workspace",str(root/"projects")],
                                   stdout=log,stderr=subprocess.STDOUT)
                try:
                    url=""
                    for _ in range(100):
                        log.seek(0)
                        text=log.read()
                        if "Open http://" in text:
                            url=text.split("Open ",1)[1].splitlines()[0];break
                        if p.poll() is not None:break
                        time.sleep(.05)
                    self.assertTrue(url,"Studio did not start")
                    origin=url.rstrip("/")
                    self.assertGreaterEqual(int(origin.rsplit(":",1)[1]),port)
                    self.assertEqual(url,origin+"/")
                    opener=urllib.request.build_opener(urllib.request.HTTPCookieProcessor(http.cookiejar.CookieJar()))
                    with self.assertRaises(urllib.error.HTTPError) as denied:
                        urllib.request.urlopen(url+"api/projects",timeout=10)
                    self.assertEqual(denied.exception.code,403)
                    def req(route,data=None,headers=None):
                        h={"Origin":origin,**(headers or {})}
                        if isinstance(data,dict):
                            data=json.dumps(data).encode();h["Content-Type"]="application/json"
                        with opener.open(urllib.request.Request(url+route,data=data,headers=h),timeout=10) as r:
                            return r.read()
                    self.assertIn(b"HDRer",req(""))
                    self.assertIn(b"fetch",req("studio.js"))
                    for route,data,headers in [("api/projects",None,{"Sec-Fetch-Site":"cross-site"}),("api/projects",None,{"Host":"example.com"}),("api/projects",{"name":"Forbidden"},{"Origin":"https://example.com"})]:
                        with self.assertRaises(urllib.error.HTTPError):req(route,data,headers)
                    project=json.loads(req("api/projects",{"name":"Test"}))["id"]
                    image=np.random.default_rng(1).integers(0,256,(100,140,3),np.uint8)
                    ok,buf=cv.imencode(".png",image);self.assertTrue(ok)
                    with self.assertRaises(urllib.error.HTTPError):
                        req(f"api/{project}/upload",buf.tobytes(),{"X-Filename":"photo.DNG","X-Photo-Type":"jpeg"})
                    imported=json.loads(req(f"api/{project}/upload",buf.tobytes(),{"X-Filename":"photo.png","X-Photo-Type":"jpeg"}))
                    self.assertEqual(imported["import_mode"],"jpeg")
                    with self.assertRaises(urllib.error.HTTPError):
                        req(f"api/{project}/upload",buf.tobytes(),{"X-Filename":"photo.DNG","X-Photo-Type":"raw"})
                    imported=json.loads(req(f"api/{project}"))
                    self.assertEqual(imported["count"],1)
                    self.assertEqual(imported["import_mode"],"jpeg")
                    req(f"api/{project}/analyze",{"mode":"jpeg"})
                    for _ in range(100):
                        state=json.loads(req(f"api/{project}"))
                        if state["status"]!="analyzing":break
                        time.sleep(.1)
                    self.assertEqual(state["status"],"review",state["log"])
                    self.assertEqual(state["progress"]["overall"],100)
                    self.assertIn("Generate thumbnails",state["progress"]["path"])
                    visual=state["live_preview"]
                    self.assertIsNotNone(visual)
                    self.assertTrue(req(f"api/{project}/live-preview/"+visual["file"]).startswith(b"\xff\xd8"))
                    self.assertGreaterEqual(state["progress"]["elapsed_seconds"],0)
                    self.assertEqual(state["analysis"]["groups"],[[0]])
                    self.assertGreater(len(req(f"api/{project}/thumb/0")),100)
                    result=json.loads(req(f"api/{project}/review",{"groups":[[0]]}))
                    self.assertEqual(result["review"],[[0]])
                    with self.assertRaises(urllib.error.HTTPError):
                        req(f"api/{project}/review",{"groups":[[0],[0]]})
                    # Exercise actual SDR stack rendering through the browser API.
                    pid=json.loads(req("api/projects",{"name":"Noise stack"}))["id"]
                    rng=np.random.default_rng(42)
                    scene=rng.integers(30,220,(200,280,3),np.uint8)
                    for i in range(3):
                        noisy=np.clip(scene.astype(float)+rng.normal(0,3,scene.shape),0,255).astype(np.uint8)
                        ok,buf=cv.imencode(".png",noisy);self.assertTrue(ok)
                        req(f"api/{pid}/upload",buf.tobytes(),{"X-Filename":f"frame{i}.png"})
                    settings={"mode":"jpeg","workflow":"denoise","quality":"fast","mp":1,"projection":"auto"}
                    req(f"api/{pid}/analyze",settings)
                    for _ in range(100):
                        st=json.loads(req(f"api/{pid}"))
                        if st["status"]!="analyzing":break
                        time.sleep(.1)
                    self.assertEqual(st["status"],"review",st["log"])
                    hashes=[row["sha256"] for row in st["analysis"]["metadata"]]
                    with self.assertRaises(urllib.error.HTTPError):
                        req(f"api/{pid}/render",{**settings,"groups":[[0,1,2]],"hashes":["stale"]})
                    req(f"api/{pid}/render",{**settings,"groups":[[0,1,2]],"hashes":hashes})
                    for _ in range(100):
                        st=json.loads(req(f"api/{pid}"))
                        if st["status"]!="rendering":break
                        time.sleep(.1)
                    self.assertEqual(st["status"],"result",st["log"])
                    self.assertEqual(st["progress"]["overall"],100)
                    self.assertIn("Generate preview and report",st["progress"]["path"])
                    self.assertTrue(st["progress"]["history"])
                    self.assertIn("Merge",st["log"])
                    self.assertIn("stitched.png",st["artifacts"])
                    self.assertNotIn("panorama.hdr",st["artifacts"])
                    self.assertGreater(len(req(f"api/{pid}/download/stitched.png")),100)
                    # Cleanup must preserve input data and current output until
                    # the user explicitly selects a full processing reset.
                    path=root/"projects"/pid
                    originals={x.name:x.read_bytes() for x in (path/"input").iterdir()}
                    old=path/"renders"/"abcdef0123456789"
                    old.mkdir();(old/"old.hdr").write_bytes(b"old")
                    cache=path/"checkpoints";cache.mkdir(exist_ok=True)
                    (cache/"cache.bin").write_bytes(b"cache")
                    with self.assertRaises(urllib.error.HTTPError):
                        req(f"api/{pid}/cleanup",{"mode":"restart"})
                    cleaned=json.loads(req(f"api/{pid}/cleanup",{"mode":"cache","confirmed":True}))
                    self.assertEqual(cleaned["status"],"result")
                    self.assertFalse(old.exists())
                    self.assertFalse(cache.exists())
                    self.assertIn("stitched.png",cleaned["artifacts"])
                    self.assertGreater(len(req(f"api/{pid}/download/stitched.png")),100)
                    reset=json.loads(req(f"api/{pid}/cleanup",{"mode":"restart","confirmed":True}))
                    self.assertEqual(reset["status"],"import")
                    self.assertEqual(reset["count"],3)
                    self.assertIsNone(reset["analysis"])
                    self.assertEqual(reset["artifacts"],[])
                    self.assertIsNone(reset["attempt"])
                    self.assertFalse((path/"renders").exists())
                    self.assertEqual({x.name:x.read_bytes() for x in (path/"input").iterdir()},originals)
                    req(f"api/{pid}/analyze",settings)
                    for _ in range(100):
                        reset=json.loads(req(f"api/{pid}"))
                        if reset["status"]!="analyzing":break
                        time.sleep(.1)
                    self.assertEqual(reset["status"],"review",reset["log"])
                finally:
                    p.terminate();p.wait(timeout=10)


if __name__=="__main__":
    unittest.main()
