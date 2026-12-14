"""Persistent cache of completed angle merges; panorama stage is rerun on resume."""
from contextlib import contextmanager
import fcntl
import hashlib
import json
from pathlib import Path
import os
import tempfile

import cv2 as cv
import numpy as np


def fingerprint(report,settings):
    root=Path(__file__).resolve().parent
    modules=["auto.py","analyze.py","metadata.py","registration.py",
             "localwarp.py","meshwarp.py","frame_store.py","radiance.py","lens.py","hdrer.py","checkpoint.py"]
    data={"records":report["metadata"],"groups":report["groups"],"settings":settings,
          "opencv":cv.__version__,"numpy":np.__version__,
          "code":{p:hashlib.sha256((root/p).read_bytes()).hexdigest() for p in modules}}
    if any(not r.get("sha256") for r in data["records"]):
        raise ValueError("Cannot checkpoint sources without content hashes")
    return hashlib.sha256(json.dumps(data,sort_keys=True,allow_nan=False).encode()).hexdigest()


@contextmanager
def session(directory,key):
    if directory is None:
        yield None
        return
    root=Path(directory).expanduser().resolve()/key
    root.mkdir(parents=True,exist_ok=True)
    with (root/"job.lock").open("a+b") as lock:
        try:
            fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise ValueError("Another process owns this checkpoint") from exc
        try:
            yield root
        finally:
            fcntl.flock(lock,fcntl.LOCK_UN)


def save(root,index,group,entry,hdr,mask,reference,crf):
    if root is None:
        return
    from frame_store import require_disk
    require_disk(root,hdr.nbytes+mask.nbytes+reference.nbytes+crf.nbytes+65536)
    dest=root/f"angle-{index:06d}.npz"
    fd,name=tempfile.mkstemp(prefix=".angle-",suffix=".npz",dir=root)
    try:
        with os.fdopen(fd,"wb") as f:
            np.savez(f,hdr=hdr,mask=mask,reference=reference,crf=crf,
                     record=json.dumps({"group":group,"entry":entry},allow_nan=False))
            f.flush()
            os.fsync(f.fileno())
        os.replace(name,dest)
        dfd=os.open(root,os.O_RDONLY)
        try:
            os.fsync(dfd)
        finally:
            os.close(dfd)
    finally:
        Path(name).unlink(missing_ok=True)


def load(root,index,group):
    if root is None:
        return None
    file=root/f"angle-{index:06d}.npz"
    if not file.exists():
        return None
    # No pickle or executable serialization; malformed cache is never accepted.
    with np.load(file,allow_pickle=False) as d:
        record=json.loads(str(d["record"].item()))
        hdr,mask,reference,crf=(d[k] for k in ("hdr","mask","reference","crf"))
    if (record["group"]!=group or record["entry"]["reference"] not in group
        or hdr.dtype!=np.float32 or hdr.ndim!=3 or hdr.shape[2]!=3
        or mask.shape!=hdr.shape[:2] or mask.dtype!=np.bool_
        or reference.shape!=hdr.shape or reference.dtype!=np.uint8
        or crf.shape!=(256,1,3) or not np.isfinite(crf).all() or np.any(crf<=0)
        or not np.isfinite(hdr).all() or not mask.any()):
        raise ValueError(f"Invalid angle checkpoint {file}; remove it and rerun")
    return hdr,mask,reference,crf,record["entry"]
