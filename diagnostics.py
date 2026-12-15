"""Opt-in stage inspection. Never modify reconstruction data."""
import json
import os
import shutil
from pathlib import Path

import cv2 as cv
import numpy as np

import display_tone
import radiance

LIMIT=128*1024**2
PATCH=512
REGIONS=("top-left","top-center","top-right","middle-left","center","middle-right","bottom-left","bottom-center","bottom-right")


def regions(shape):
    h,w=shape[:2]
    ph,pw=min(PATCH,h),min(PATCH,w)
    for name in REGIONS:
        y=0 if name.startswith("top") else h-ph if name.startswith("bottom") else (h-ph)//2
        x=0 if name.endswith("left") else w-pw if name.endswith("right") else (w-pw)//2
        yield name,(y,x,ph,pw)


def srgb_curve(crf):
    x=np.arange(256,dtype=np.float32)/255
    lin=np.where(x<=.04045,x/12.92,((x+.055)/1.055)**2.4)
    # Use a single common normalization, not three channel gains.
    scale=float(np.exp(np.log(crf[128,0,:]).mean()))/float(lin[128])
    return np.repeat(np.maximum(lin*scale,1e-12)[:,None,None],3,axis=2)


class Capture:
    def __init__(self,root):
        self.root=Path(root)
        self.root.mkdir(exist_ok=True,parents=True)
        self.entries={}
        self.curves=None
        self.warnings=[]
        self.used=sum(p.stat().st_size for p in self.root.glob("*.png") if p.is_file() and not p.is_symlink())
        if os.environ.get("HDRER_DIAGNOSTICS_RETRY")=="1":
            try:
                old=json.loads((self.root/"manifest.json").read_text())
                self.entries={s["id"]:s for s in old["stages"]}
                self.curves=old.get("curves")
                self.warnings=old.get("warnings",[])
            except (OSError,ValueError,KeyError,TypeError):pass
        self.publish()

    def publish(self):
        tmp=self.root/".manifest.tmp"
        tmp.write_text(json.dumps({"stages":list(self.entries.values()),"curves":self.curves,
            "warnings":self.warnings,"bytes":self.used,"limit":LIMIT},allow_nan=False))
        os.replace(tmp,self.root/"manifest.json")

    def warn(self,message):
        if message not in self.warnings:self.warnings.append(message)
        self.publish()

    def put(self,stage,label,region,img,shape,bounds,space,detail=""):
        name=f"{stage}-{region}.png"
        ok,buf=cv.imencode(".png",img,[cv.IMWRITE_PNG_COMPRESSION,3])
        if not ok:raise ValueError("Diagnostic PNG encoding failed")
        dst=self.root/name
        previous=dst.stat().st_size if dst.exists() else 0
        if shutil.disk_usage(self.root).free < buf.nbytes+64*1024**2:
            self.warn("Low free storage; remaining diagnostic crops were omitted.")
            return
        # Reserve half the allowance for merged and panorama evidence, even
        # when a large bracket has many original and registered frames.
        budget=LIMIT//2 if stage.startswith(("source-","aligned-")) else LIMIT
        if self.used+buf.nbytes-previous>budget:
            self.warn("Diagnostic storage allowance reached; some crops were omitted.")
            return
        tmp=self.root/".image.tmp"
        tmp.write_bytes(buf.tobytes())
        os.replace(tmp,dst)
        self.used+=buf.nbytes-previous
        entry=self.entries.setdefault(stage,{"id":stage,"label":label,"space":space,
            "detail":detail,"width":int(shape[1]),"height":int(shape[0]),"regions":{}})
        entry["regions"][region]={"file":name,"bounds":list(bounds)}

    def capture(self,stage,label,image,*,mask=None,key=None,linear=False,space="angle",detail=""):
        for region,(y,x,h,w) in regions(image.shape):
            block=image[y:y+h,x:x+w]
            if key is not None:
                if linear:
                    # Fixed exposure + sRGB encoding only; no shoulder.
                    v=np.clip(block*(.18/key),0,1)
                    v=np.where(v<=.0031308,12.92*v,1.055*v**(1/2.4)-.055)
                    out=np.round(v*65535).astype(np.uint16)
                else:
                    out=display_tone.encode(block,key)
            else:out=block.copy()
            if mask is not None:out[~mask[y:y+h,x:x+w]]=0
            self.put(stage,label,region,out,image.shape,(y,x,h,w),space,detail)
        self.publish()

    def compare_response(self,aligned,times,crf,ref,merged,mask,method="calibrated"):
        alt=srgb_curve(crf)
        self.curves={"calibrated":crf[:,0,:].tolist(),"srgb":alt[:,0,:].tolist(),
                     "channels":["B","G","R"],"normalization":"sRGB matched to geometric mean of calibrated code 128"}
        key=display_tone.exposure_key(merged,mask)
        actual_id,actual_label,other_id,other_label,other_curve=(
            ("srgb","Merged HDR · sRGB assumption","merged","Merged HDR · calibrated response",crf)
            if method=="srgb" else ("merged","Merged HDR · calibrated response","srgb","Merged HDR · sRGB assumption",alt))
        self.capture(actual_id,actual_label,merged,mask=mask,key=key,
                     detail="Selected reconstruction · same display exposure as alternative")
        for region,(y,x,h,w) in regions(merged.shape):
            # Match the full merge's three-pixel dilation halo in both axes.
            t,l=max(0,y-3),max(0,x-3)
            b,r=min(merged.shape[0],y+h+3),min(merged.shape[1],x+w+3)
            sub=[(i,im[t:b,l:r],valid[t:b,l:r],info) for i,im,valid,info in aligned]
            result,valid,_,_,_=radiance._merge_strip(sub,times,other_curve,ref)
            core=(slice(y-t,y-t+h),slice(x-l,x-l+w))
            out=display_tone.encode(result[core],key)
            out[~valid[core]]=0
            self.put(other_id,other_label,region,out,merged.shape,(y,x,h,w),
                     "angle","Diagnostic alternative only; not used for the master")
        self.publish()


def safely(capture,operation,*args,**kwargs):
    if capture is None:return
    try:
        getattr(capture,operation)(*args,**kwargs)
    except (OSError,ValueError,cv.error,MemoryError) as exc:
        print(f"Diagnostic capture incomplete: {exc}",flush=True)
        try:capture.warn(str(exc))
        except OSError:pass
