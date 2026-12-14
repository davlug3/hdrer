"""Best-effort, local-only rendering previews. Never change render buffers."""
import json
import os
from pathlib import Path
import secrets
import time

import cv2 as cv
import numpy as np

_last=0.
_warned=False
LIMIT=720
INTERVAL=2.0


def enabled():
    return bool(os.environ.get("HDRER_LIVE_PREVIEW_DIR"))


def sample(image,mask=None,rows=None,linear=False,limit=LIMIT):
    """Subsample before conversion: do not allocate a full-resolution copy."""
    h,w=image.shape[:2]
    step=max(1,(max(h,w)+limit-1)//limit)
    count=h if rows is None else max(0,min(h,int(rows)))
    # Allocate only preview-sized data and never read unfinished rows.
    sh,sw=(h+step-1)//step,(w+step-1)//step
    out=np.zeros((sh,sw,3),np.uint8)
    n=(count+step-1)//step
    if not n:return out
    a=np.asarray(image[:count:step,::step])
    valid=np.asarray(mask[:count:step,::step],dtype=bool) if mask is not None else np.ones(a.shape[:2],bool)
    if a.ndim==2:a=np.repeat(a[...,None],3,axis=2)
    if a.dtype==np.uint8 and not linear:
        rgb=a.copy()
    else:
        x=np.nan_to_num(a.astype(np.float32),nan=0.,posinf=0.,neginf=0.)
        if np.issubdtype(a.dtype,np.integer):x/=np.iinfo(a.dtype).max
        x=np.maximum(x,0)
        if linear or np.issubdtype(a.dtype,np.floating):
            lum=x@np.array([.0722,.7152,.2126],np.float32)
            values=lum[valid&(lum>0)]
            key=max(float(np.median(values)) if values.size else 1.,1e-8)
            x=np.clip(x/(key+lum[...,None]),0,1)
            x=np.where(x<=.0031308,12.92*x,1.055*x**(1/2.4)-.055)
        rgb=np.round(np.clip(x,0,1)*255).astype(np.uint8)
    rgb[~valid]=0
    out[:n]=rgb
    return out


def publish(image,title,detail="",*,mask=None,reference=None,linear=False,rows=None,force=False):
    """Atomically publish a small JPEG + metadata. Retain at most four frames."""
    global _last,_warned
    directory=os.environ.get("HDRER_LIVE_PREVIEW_DIR")
    if not directory:return
    now=time.monotonic()
    if not force and now-_last<INTERVAL:return
    _last=now
    root=Path(directory)
    name="live-"+secrets.token_hex(8)+".jpg"
    dst=root/name
    tmp=root/".preview.tmp.jpg"
    meta=root/".current.tmp"
    try:
        root.mkdir(parents=True,exist_ok=True)
        thumb=sample(image,mask,rows,linear,limit=LIMIT//2 if reference is not None else LIMIT)
        if reference is not None:
            ref=sample(reference,limit=LIMIT//2)
            h=max(ref.shape[0],thumb.shape[0])
            composite=np.zeros((h,ref.shape[1]+thumb.shape[1]+4,3),np.uint8)
            composite[:ref.shape[0],:ref.shape[1]]=ref
            composite[:thumb.shape[0],ref.shape[1]+4:]=thumb
            thumb=composite
        if not cv.imwrite(str(tmp),thumb,[cv.IMWRITE_JPEG_QUALITY,80]):
            raise ValueError("JPEG preview encoder failed")
        os.replace(tmp,dst)
        meta.write_text(json.dumps({"file":name,"title":str(title),"detail":str(detail),
            "updated_at":time.time(),"comparison":reference is not None,
            "width":int(image.shape[1]),"height":int(image.shape[0]),
            "rows":None if rows is None else int(rows)},allow_nan=False))
        os.replace(meta,root/"current.json")
        older=sorted((p for p in root.glob("live-*.jpg") if p!=dst),key=lambda p:p.stat().st_mtime,reverse=True)
        for path in older[3:]:path.unlink(missing_ok=True)
    except (OSError,ValueError,TypeError,cv.error,MemoryError) as exc:
        if not _warned:
            print(f"Live preview unavailable (render continues): {exc}",flush=True)
            _warned=True
    finally:
        for path in (tmp,meta):
            try:path.unlink(missing_ok=True)
            except OSError:pass
