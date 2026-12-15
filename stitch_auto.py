"""Ordinary photo mosaics: no shutter metadata or HDR reconstruction required."""
import argparse
import json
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
import frame_store
import hdrer
import multiband
import projection
import registration
import seams
import tiles


def linearize(im):
    x=im.astype(np.float32)/255
    return np.where(x<=.04045,x/12.92,((x+.055)/1.055)**2.4).astype(np.float32)


def encode(im):
    x=np.clip(im,0,1)
    return np.round(np.where(x<=.0031308,12.92*x,1.055*x**(1/2.4)-.055)*65535).astype(np.uint16)


def crop_bounds(mask, crop):
    """Conservative largest covered rectangle on block grid; no invented pixels."""
    ys=np.flatnonzero(mask.any(axis=1));xs=np.flatnonzero(mask.any(axis=0))
    if not len(ys) or not len(xs):
        raise ValueError("No valid stitched coverage")
    x0,x1=int(xs[0]),int(xs[-1])+1
    y0,y1=int(ys[0]),int(ys[-1])+1
    m=mask[y0:y1,x0:x1]
    if not crop or m.all():
        return x0,y0,x1,y1
    step=max(1,int(np.ceil(max(m.shape)/384)))
    ystarts=np.arange(0,m.shape[0],step);xstarts=np.arange(0,m.shape[1],step)
    # logical AND over exact source blocks, including partial edge blocks.
    grid=np.empty((len(ystarts),len(xstarts)),bool)
    for i,y in enumerate(ystarts):
        grid[i]=np.logical_and.reduceat(m[y:y+step].all(axis=0),xstarts)
    heights=np.zeros(grid.shape[1],int)
    best=(0,0,0,0);area=0
    for y,row in enumerate(grid):
        heights=np.where(row,heights+1,0)
        stack=[]
        for x,v in enumerate([*heights,0]):
            start=x
            while stack and stack[-1][1]>v:
                i,h=stack.pop();start=i
                if h*(x-i)>area:
                    area=h*(x-i);best=(i,y-h+1,x,y+1)
            if not stack or stack[-1][1]<v:stack.append((start,v))
    if not area:
        raise ValueError("No fully covered crop; disable rectangular crop")
    a,b,c,d=best
    return tuple(map(int,(x0+a*step,y0+b*step,min(x1,x0+c*step),min(y1,y0+d*step))))


def compose_views(files,features,proxies,max_mp,mode,quality,root,report):
    progress.phase('Solve panorama geometry',.72,.80,mode)
    print("Solve overlapping views and blend",flush=True)
    tile=frame_store.tile_size()
    if mode=="planar" or len(files)==1:
        transforms,loops=auto.geometry(features)
        if any(e["max_disagreement_px"]>max(8,features[e["b"]][3][0]*.02) for e in loops):
            raise ValueError("Inconsistent flat geometry; try cylindrical or spherical projection")
        report["geometry"]={"mode":"planar","loop_disagreement":loops}
        progress.phase('Blend panorama',.80,.94)
        if quality=="best":
            try:files,report["seams"]=seams.optimize(files,features,transforms,root)
            except (ValueError,cv.error,MemoryError) as exc:report["warnings"].append("Seam fallback: "+str(exc))
            im,mask=multiband.compose(files,features,transforms,max_mp,root,tile=tile)
        else:
            im,mask=tiles.compose(files,features,transforms,max_mp,root,tile=tile)
    else:
        solution=projection.solve(proxies,[f[3] for f in features],mode,False)
        progress.phase('Project and blend panorama',.80,.94)
        im,mask=projection.compose(files,solution,max_mp,root,
            seam_mode="graphcut" if quality=="best" else "feather",
            blend_mode="multiband" if quality=="best" else "feather",tile_size=tile)
        report["geometry"]=solution[-1]
    return im,mask


def run(folder,output,report_path,preview,max_mp=24,mode="planar",quality="best",partial=False,crop=True):
    paths=[Path(output),Path(report_path),Path(preview)]
    if len({p.resolve() for p in paths})!=3 or any(p.exists() for p in paths):
        raise ValueError("Use distinct new output paths")
    if paths[0].suffix.lower()!=".png" or paths[2].suffix.lower()!=".png":
        raise ValueError("SDR stitch master and preview must be PNG")
    report={"status":"rendering","workflow":"photo_stitch","radiance_model":"display-referred SDR, assumed sRGB","warnings":[]}
    try:
        progress.phase('Inspect source photos',0,.20)
        inventory=analyze.analyze(folder)
        report.update(source_images=inventory["images"],duplicates=inventory["duplicates"],rejected=inventory["rejected"])
        if len(inventory["images"])<2 or (inventory["rejected"] and not partial):
            raise ValueError("Need at least two readable photos; inspect rejected files")
        with tempfile.TemporaryDirectory(prefix="hdrer-sdr-",dir=paths[0].parent) as tmp:
            root=Path(tmp);files=[];features=[];proxies=[]
            progress.phase('Prepare source views',.20,.72)
            for i,path in enumerate(inventory["images"]):
                progress.update('Decode and prepare image',i,len(inventory['images']),f'View {i+1}')
                print(f"Prepare view {i+1}/{len(inventory['images'])}",flush=True)
                im=hdrer.read_image(path)
                live_preview.publish(im,f'Prepare view {i+1}/{len(inventory["images"])}')
                h,w=im.shape[:2]
                if h*w>max_mp*1e6:
                    raise ValueError("Source exceeds configured pixel limit")
                features.append(hdrer.proxy(im))
                if mode!="planar":
                    proxies.append(registration.proxy(im,1200)[0])
                dst=root/f"view-{i}.npz"
                np.savez(dst,hdr=linearize(im),mask=np.ones((h,w),bool))
                files.append(dst)
            im,mask=compose_views(files,features,proxies,max_mp,mode,quality,root,report)
            progress.phase('Crop and encode SDR result',.94,.98)
            x0,y0,x1,y1=crop_bounds(mask,crop)
            output16=frame_store.Store(root/"output").array((y1-y0,x1-x0,3),np.uint16)
            for y in range(y0,y1,128):
                progress.update('Encode 16-bit image',y-y0,y1-y0,'Image rows')
                end=min(y+128,y1)
                output16[y-y0:end-y0]=encode(im[y:end,x0:x1])
            live_preview.publish(output16,'Stitched panorama · final SDR preview',force=True)
            progress.update('Write PNG master')
            if not cv.imwrite(str(paths[0]),output16):raise ValueError("Cannot encode SDR master")
            progress.phase('Generate preview and report',.98,.99)
            h,w=output16.shape[:2]
            scale=min(1.,1600/max(h,w))
            small=cv.resize(output16,(max(1,round(w*scale)),max(1,round(h*scale))),interpolation=cv.INTER_AREA) if scale<1 else output16
            if not cv.imwrite(str(paths[2]),small):raise ValueError("Cannot encode preview")
            report.update(status="completed",dimensions=[w,h],crop=[x0,y0,x1,y1],
                          coverage_fraction=float(mask.mean()),output_coverage=float(mask[y0:y1,x0:x1].mean()))
    except Exception as exc:
        report.update(status="failed",error=str(exc));raise
    finally:
        paths[1].write_text(json.dumps(report,allow_nan=False,indent=2))
    return report


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("folder");p.add_argument("-o","--output",required=True)
    p.add_argument("--report",required=True);p.add_argument("--preview",required=True)
    p.add_argument("--max-mp",type=int,default=24);p.add_argument("--projection",choices=["planar","cylindrical","spherical"],default="planar")
    p.add_argument("--quality",choices=["best","fast"],default="best")
    p.add_argument("--allow-partial",action="store_true");p.add_argument("--no-crop",action="store_true")
    a=p.parse_args();performance.configure(cv)
    if not 1<=a.max_mp<=200:p.error("Invalid pixel limit")
    try:run(a.folder,a.output,a.report,a.preview,a.max_mp,a.projection,a.quality,a.allow_partial,not a.no_crop)
    except (ValueError,OSError,cv.error,MemoryError,np.linalg.LinAlgError) as exc:print(str(exc),file=sys.stderr);return 1
    return 0


if __name__=="__main__":sys.exit(main())
