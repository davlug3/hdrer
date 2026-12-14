"""Tiled planar compositor; full-frame codec/export may still allocate memory."""
from pathlib import Path
import shutil

import progress
import live_preview
import cv2 as cv
import numpy as np

import hdrer


def compose(files, features, transforms, max_mp, workspace, tile=512, feather=64):
    boxes=[hdrer.bounds(H,f[3]) for H,f in zip(transforms,features)]
    lo=np.min([a for a,b in boxes],axis=0)
    hi=np.max([b for a,b in boxes],axis=0)
    w,h=map(int,hi-lo)
    if min(w,h)<=0 or max(w,h)>=32767 or w*h>max_mp*1_000_000:
        raise ValueError(f"Canvas {w}x{h} exceeds limits; no silent rescale")
    if tile<128 or feather<1:
        raise ValueError("Invalid tile settings")
    # Disk-backed accumulation plus output/coverage. Reserve space up front.
    need=w*h*29
    if shutil.disk_usage(workspace).free<need:
        raise ValueError(f"Insufficient working disk space: need at least {need} bytes")
    workspace=Path(workspace)
    accum=np.memmap(workspace/"sum.f32",dtype=np.float32,mode="w+",shape=(h,w,3))
    weights=np.memmap(workspace/"weights.f32",dtype=np.float32,mode="w+",shape=(h,w))
    accum[:]=0
    weights[:]=0
    # Load one full-resolution angle at a time. Render canvas tiles with halo.
    # A halo greater than the feather radius makes distance weights tile-invariant.
    halo=feather+8
    for i,(file,H,(a,b)) in enumerate(zip(files,transforms,boxes)):
        progress.update('Warp and accumulate panorama views',i,len(files),f'View {i+1} of {len(files)}',fraction=.8*i/len(files))
        with np.load(file) as data:
            img,mask=data["hdr"],data["mask"].astype(np.float32)
        premult=img*mask[...,None]
        del img
        x0,y0=map(int,a-lo)
        x1,y1=map(int,b-lo)
        for y in range(max(0,y0),min(h,y1),tile):
            progress.update(f'Accumulate feather tiles · view {i+1}',y-max(0,y0),max(1,min(h,y1)-max(0,y0)),f'View {i+1} of {len(files)}; image rows',fraction=.8*(i+(y-max(0,y0))/max(1,min(h,y1)-max(0,y0)))/len(files))
            for x in range(max(0,x0),min(w,x1),tile):
                xe,ye=min(x+tile,x1,w),min(y+tile,y1,h)
                left,top=x-halo,y-halo
                rw,rh=xe-x+2*halo,ye-y+2*halo
                T=np.array([[1.,0.,-float(lo[0]+left)],
                            [0.,1.,-float(lo[1]+top)],[0.,0.,1.]])@H
                coverage=cv.warpPerspective(mask,T,(rw,rh))
                color=cv.warpPerspective(premult,T,(rw,rh))
                color/=np.maximum(coverage,1e-8)[...,None]
                valid=(coverage>.99).astype(np.uint8)
                dist=cv.distanceTransform(np.pad(valid,1),cv.DIST_L2,3)[1:-1,1:-1]
                weight=np.minimum(dist/feather,1.)
                sy=slice(halo,halo+ye-y)
                sx=slice(halo,halo+xe-x)
                core=weight[sy,sx]
                accum[y:ye,x:xe]+=color[sy,sx]*core[...,None]
                weights[y:ye,x:xe]+=core
        del mask,premult
    result=np.memmap(workspace/"panorama.f32",dtype=np.float32,mode="w+",shape=(h,w,3))
    coverage=np.memmap(workspace/"coverage.bool",dtype=np.bool_,mode="w+",shape=(h,w))
    for y in range(0,h,tile):
        progress.update('Normalize blended panorama',y,h,'Canvas rows',fraction=.8+.2*y/h)
        for x in range(0,w,tile):
            yy,xx=slice(y,min(y+tile,h)),slice(x,min(x+tile,w))
            wt=weights[yy,xx]
            result[yy,xx]=accum[yy,xx]/np.maximum(wt,1e-12)[...,None]
            coverage[yy,xx]=wt>0
        live_preview.publish(result,'Panorama · feather blending',f'{min(y+tile,h)}/{h} canvas rows finished',mask=coverage,linear=True,rows=min(y+tile,h))
    live_preview.publish(result,'Panorama · blend complete',mask=coverage,linear=True,force=True)
    result.flush()
    coverage.flush()
    return result,coverage
