"""Mask-aware floating-point Laplacian blending with aligned tile halos.

The temporary warped views are disk-backed. Working memory scales with one
source image and one tile pyramid, not the full panorama canvas.
"""
from pathlib import Path
import shutil

import progress
import live_preview
import cv2 as cv
import numpy as np

from hdrer import bounds


def _divide(color, weight):
    return np.divide(color, weight[...,None], out=np.zeros_like(color),
                     where=weight[...,None]>1e-8)


def _up(x, size):
    return cv.pyrUp(x, dstsize=(size[1],size[0]))


def _pyramid(color, valid, levels):
    # Normalized convolution keeps invalid black borders out of the radiance.
    weights=[valid.astype(np.float32)]
    images=[color.astype(np.float32,copy=False)]
    for _ in range(levels):
        weight=cv.pyrDown(weights[-1])
        images.append(_divide(cv.pyrDown(images[-1]*weights[-1][...,None]),weight))
        weights.append(weight)
    bands=[]
    for i in range(levels):
        coarse=_divide(_up(images[i+1]*weights[i+1][...,None],weights[i].shape),
                       _up(weights[i+1],weights[i].shape))
        bands.append((images[i]-coarse)* (weights[i]>1e-8)[...,None])
    bands.append(images[-1])
    return bands,weights


def blend_patch(sources, shape, levels):
    """Blend a stream of (float RGB/BGR, boolean mask) patches."""
    dims=[shape]
    for _ in range(levels):
        h,w=dims[-1]
        dims.append(((h+1)//2,(w+1)//2))
    sums=[np.zeros((h,w,3),np.float32) for h,w in dims]
    weights=[np.zeros((h,w),np.float32) for h,w in dims]
    union=np.zeros(shape,bool)
    for color,mask in sources:
        if not mask.any():
            continue
        union|=mask
        bands,ws=_pyramid(color,mask,levels)
        for i,(b,w) in enumerate(zip(bands,ws)):
            sums[i]+=b*w[...,None]
            weights[i]+=w
    bands=[_divide(s,w) for s,w in zip(sums,weights)]
    out=bands[-1]
    for i in range(levels-1,-1,-1):
        support=weights[i+1]
        out=bands[i]+_divide(_up(out*support[...,None],dims[i]),_up(support,dims[i]))
    # Small negative ringing is not physically meaningful radiance.
    np.maximum(out,0,out=out)
    out[~union]=0
    return out,union


def compose(files,features,transforms,max_mp,workspace,tile=512,levels=4):
    if levels not in range(1,6) or tile<128 or tile%(2**levels):
        raise ValueError("Tile must be a multiple of 2**levels; use 1–5 bands")
    boxes=[bounds(H,f[3]) for H,f in zip(transforms,features)]
    lo=np.min([a for a,b in boxes],axis=0)
    hi=np.max([b for a,b in boxes],axis=0)
    w,h=map(int,hi-lo)
    if min(w,h)<=0 or max(w,h)>=32767 or w*h>max_mp*1e6:
        raise ValueError("Multiband canvas exceeds configured limits")
    if any(np.any(b<=a) or max(b-a)>=32767 for a,b in boxes):
        raise ValueError("Invalid multiband source bounds")
    root=Path(workspace)
    need=w*h*13+sum(int(np.prod(b-a))*13 for a,b in boxes)
    if shutil.disk_usage(root).free<need:
        raise ValueError(f"Insufficient multiband workspace: need at least {need} bytes")
    views=[]
    for i,(file,H,(a,b)) in enumerate(zip(files,transforms,boxes)):
        progress.update('Prepare multiband source views',i,len(files),f'View {i+1} of {len(files)}',fraction=.45*i/len(files))
        rw,rh=map(int,b-a)
        with np.load(file) as data:
            img=data["hdr"]
            mask=data["mask"].astype(np.float32)
        premult=img*mask[...,None]
        del img
        color=np.memmap(root/f"mb-view-{i}.f32",dtype=np.float32,mode="w+",shape=(rh,rw,3))
        valid=np.memmap(root/f"mb-mask-{i}.bool",dtype=np.bool_,mode="w+",shape=(rh,rw))
        for y in range(0,rh,tile):
            progress.update(f'Project view {i+1} tiles',y,rh,f'View {i+1} of {len(files)}; image rows',fraction=.45*(i+y/rh)/len(files))
            for x in range(0,rw,tile):
                th,tw=min(tile,rh-y),min(tile,rw-x)
                shift=np.array([[1.,0.,-float(a[0]+x)],
                                [0.,1.,-float(a[1]+y)],[0.,0.,1.]])
                T=shift@H
                c=cv.warpPerspective(mask,T,(tw,th),flags=cv.INTER_LINEAR)
                p=cv.warpPerspective(premult,T,(tw,th),flags=cv.INTER_LINEAR)
                yy,xx=slice(y,y+th),slice(x,x+tw)
                valid[yy,xx]=c>.99
                color[yy,xx]=_divide(p,c)
        live_preview.publish(color,f'Projected view {i+1}/{len(files)}','Warped image before multiband blending',mask=valid,linear=True)
        color.flush();valid.flush()
        views.append((color,valid,a-lo,b-lo))
        del mask,premult
    out=np.memmap(root/"mb-output.f32",dtype=np.float32,mode="w+",shape=(h,w,3))
    coverage=np.memmap(root/"mb-coverage.bool",dtype=np.bool_,mode="w+",shape=(h,w))
    # Pyramid phase is shared across tiles; halo exceeds the filter footprint.
    halo=8*(2**levels)
    for y in range(0,h,tile):
        progress.update('Blend multiband panorama tiles',y,h,'Canvas rows',fraction=.45+.55*y/h)
        for x in range(0,w,tile):
            xe,ye=min(w,x+tile),min(h,y+tile)
            left,top=x-halo,y-halo
            right,bottom=xe+halo,ye+halo
            shape=(bottom-top,right-left)
            def patches():
                for color,valid,a,b in views:
                    xa,ya=max(left,int(a[0])),max(top,int(a[1]))
                    xb,yb=min(right,int(b[0])),min(bottom,int(b[1]))
                    if xb<=xa or yb<=ya:
                        continue
                    p=np.zeros((*shape,3),np.float32)
                    m=np.zeros(shape,bool)
                    dest=(slice(ya-top,yb-top),slice(xa-left,xb-left))
                    src=(slice(ya-a[1],yb-a[1]),slice(xa-a[0],xb-a[0]))
                    p[dest]=color[src];m[dest]=valid[src]
                    yield p,m
            result,mask=blend_patch(patches(),shape,levels)
            core=(slice(halo,halo+ye-y),slice(halo,halo+xe-x))
            out[y:ye,x:xe]=result[core]
            coverage[y:ye,x:xe]=mask[core]
        live_preview.publish(out,'Panorama · multiband blending',f'{min(y+tile,h)}/{h} canvas rows finished',mask=coverage,linear=True,rows=min(y+tile,h))
    live_preview.publish(out,'Panorama · blend complete',mask=coverage,linear=True,force=True)
    out.flush();coverage.flush()
    return out,coverage
