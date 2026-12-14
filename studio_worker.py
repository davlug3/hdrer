"""Subprocess tasks for the local studio. No network access."""
import argparse
import json
import os
import shutil
from pathlib import Path
import sys
import tempfile

import progress
import performance
import live_preview
import cv2 as cv
import numpy as np

import analyze
import auto
import raw_auto


def thumbnail(im, path, limit=360):
    h,w=im.shape[:2]
    scale=min(1.,limit/max(w,h))
    if scale<1:
        im=cv.resize(im,(max(1,round(w*scale)),max(1,round(h*scale))),interpolation=cv.INTER_AREA)
    if not cv.imwrite(str(path),im,[cv.IMWRITE_JPEG_QUALITY,86]):
        raise ValueError("Cannot write thumbnail")


def analyze_project(source, root, mode):
    progress.phase('Inspect imported photos',0,.75)
    root=Path(root)
    thumb=root/"thumbs";thumb.mkdir(exist_ok=True)
    if mode=="raw":
        # RAW grouping is performed by the native RAW renderer, not editable yet.
        from metadata import inventory
        records,warnings=inventory(sorted(p.resolve() for p in Path(source).iterdir()
                              if p.is_file() and p.suffix.lower() in raw_auto.EXT))
        records=[r for r in records if not r.get("duplicate_of")]
        if not records or any(r.get("error") for r in records):
            raise ValueError("No usable RAW input inventory")
        report={"images":[r["path"] for r in records],"metadata":records,
                "groups":[],"ambiguous":[],"rejected":[],"duplicates":[],
                "warnings":warnings+["RAW angle grouping occurs during rendering."]}
        with tempfile.TemporaryDirectory(dir=root) as tmp:
            decoder=Path(__file__).parent/"native/hdrer-raw-decode"
            progress.phase('Develop RAW thumbnails',.15,.99)
            for i,r in enumerate(records):
                progress.update('Decode thumbnail',i,len(records),f'RAW photo {i+1}')
                print(f"Preview RAW {i+1}/{len(records)}",flush=True)
                im=raw_auto.proxy(raw_auto.decode(r["path"],decoder,tmp))
                live_preview.publish(im,f'Analyzing RAW photo {i+1}/{len(records)}')
                thumbnail(im,thumb/f"{i}.jpg")
    else:
        report=analyze.analyze(source)
        if not report["images"]:
            raise ValueError("No usable images")
        progress.phase('Generate thumbnails',.75,.99)
        for i,p in enumerate(report["images"]):
            progress.update('Decode thumbnail',i,len(report['images']),f'Photo {i+1}')
            print(f"Thumbnail {i+1}/{len(report['images'])}",flush=True)
            im=cv.imread(p,cv.IMREAD_COLOR)
            if im is None: raise ValueError(f"Cannot preview {p}")
            live_preview.publish(im,f'Analyzing photo {i+1}/{len(report["images"])}')
            thumbnail(im,thumb/f"{i}.jpg")
    (root/"analysis.json").write_text(json.dumps(report,allow_nan=False))


def export(master, dest, ev=0.):
    progress.phase('Read master image',0,.25)
    master=Path(master);dest=Path(dest)
    if dest.exists(): raise ValueError("Export exists")
    if master.suffix.lower()==".png":
        return export_sdr(master,dest,ev)
    if dest.suffix.lower()==".hdr":
        tmp=dest.with_name("."+dest.stem+".tmp.hdr")
        try:
            progress.phase('Copy HDR master',.25,.99)
            shutil.copyfile(master,tmp)
            os.replace(tmp,dest)
        finally:
            tmp.unlink(missing_ok=True)
        return
    import rgbe
    im=rgbe.read(master) if master.suffix.lower()=='.hdr' else cv.imread(str(master),cv.IMREAD_UNCHANGED)
    if im is None or im.dtype!=np.float32 or im.ndim!=3 or im.shape[2]!=3:
        raise ValueError("Cannot decode float master")
    live_preview.publish(im,'Export · source HDR master',linear=True,force=True)
    ext=dest.suffix.lower()
    if ext in {".hdr",".exr"}:
        output=im
    else:
        # EV adjusts display exposure after global tone mapping; master unchanged.
        if not -4<=ev<=4: raise ValueError("Exposure outside range")
        coeff=np.array([.0722,.7152,.2126],np.float32)
        stride=max(1,int(np.sqrt(im.shape[0]*im.shape[1]/250000)))
        sample=im[::stride,::stride]@coeff
        sample=sample[sample>0]
        key=max(float(np.median(sample)) if sample.size else 1.,1e-8)/2**ev
        output=np.empty(im.shape,np.uint8 if ext==".jpg" else np.uint16)
        progress.phase('Tone map export',.25,.85)
        for y in range(0,im.shape[0],128):
            progress.update('Adjust exposure and color',y,im.shape[0],'Image rows')
            block=im[y:y+128]
            lum=block@coeff
            lin=np.clip(block/(key+lum)[...,None],0,1)
            s=np.where(lin<=.0031308,12.92*lin,1.055*lin**(1/2.4)-.055)
            output[y:y+128]=np.round(s*(255 if ext==".jpg" else 65535)).astype(output.dtype)
    progress.phase('Write export file',.85,.99,ext)
    live_preview.publish(output,'Export · prepared image',linear=ext==".exr",force=True)
    tmp=dest.with_name("."+dest.stem+".tmp"+ext)
    try:
        if not cv.imwrite(str(tmp),output,[cv.IMWRITE_JPEG_QUALITY,95] if ext==".jpg" else []):
            raise ValueError("Codec unavailable or export failed")
        os.replace(tmp,dest)
    finally:
        tmp.unlink(missing_ok=True)


def export_sdr(master,dest,ev):
    if dest.suffix.lower() not in (".png",".tiff",".jpg") or not -4<=ev<=4:
        raise ValueError("SDR photos export as PNG, TIFF or JPEG, not HDR/EXR")
    im=cv.imread(str(master),cv.IMREAD_UNCHANGED)
    if im is None or im.dtype!=np.uint16 or im.ndim!=3 or im.shape[2]!=3:
        raise ValueError("Cannot decode 16-bit SDR master")
    output=np.empty(im.shape,np.uint8 if dest.suffix==".jpg" else np.uint16)
    progress.phase('Adjust SDR exposure',.25,.85)
    for y in range(0,im.shape[0],128):
        progress.update('Encode rows',y,im.shape[0])
        x=im[y:y+128].astype(np.float32)/65535
        if ev:
            lin=np.where(x<=.04045,x/12.92,((x+.055)/1.055)**2.4)*2**ev
            lin=np.clip(lin,0,1)
            x=np.where(lin<=.0031308,12.92*lin,1.055*lin**(1/2.4)-.055)
        output[y:y+128]=np.round(x*(255 if dest.suffix==".jpg" else 65535)).astype(output.dtype)
    progress.phase('Write export file',.85,.99,dest.suffix)
    tmp=dest.with_name("."+dest.stem+".tmp"+dest.suffix)
    try:
        if not cv.imwrite(str(tmp),output,[cv.IMWRITE_JPEG_QUALITY,95] if dest.suffix==".jpg" else []):
            raise ValueError("SDR export failed")
        os.replace(tmp,dest)
    finally:
        tmp.unlink(missing_ok=True)


def main():
    p=argparse.ArgumentParser()
    s=p.add_subparsers(dest="task",required=True)
    a=s.add_parser("analyze");a.add_argument("source");a.add_argument("root");a.add_argument("mode",choices=["jpeg","raw"])
    e=s.add_parser("export");e.add_argument("master");e.add_argument("dest");e.add_argument("--ev",type=float,default=0)
    args=p.parse_args()
    performance.configure(cv)
    try:
        if args.task=="analyze": analyze_project(args.source,args.root,args.mode)
        else: export(args.master,args.dest,args.ev)
    except Exception as exc:
        print(str(exc),file=sys.stderr);return 1
    return 0


if __name__=="__main__":
    sys.exit(main())
