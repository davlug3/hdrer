"""Experimental planar panorama; float tiles, no spherical/bundle adjustment."""
import itertools
from pathlib import Path
import shutil

import cv2 as cv
import numpy as np

from hdrer import bounds, proxy, relative


def solve(images):
    features=[proxy(im) for im in images]
    edges=[]
    for i,j in itertools.combinations(range(len(images)),2):
        try:
            H=relative(features[i],features[j]) # j -> i
            a,b=bounds(H,features[j][3])
            w,h=features[i][3]
            overlap=np.maximum(0,np.minimum(b,[w,h])-np.maximum(a,[0,0]))
            fraction=float(np.prod(overlap)/max(1,w*h))
            if fraction>=.10:
                edges.append((i,j,H,fraction))
        except (ValueError,cv.error,np.linalg.LinAlgError,OverflowError):
            continue
    root=max(range(len(images)),key=lambda k:sum(e[3] for e in edges if k in e[:2]))
    transforms={root:np.eye(3)}
    while len(transforms)<len(images):
        candidates=[e for e in edges if (e[0] in transforms)!=(e[1] in transforms)]
        if not candidates:
            raise ValueError("Disconnected panorama; missing reliable overlap for groups "
                             +str(sorted(set(range(len(images)))-set(transforms))))
        i,j,H,_=max(candidates,key=lambda e:e[3])
        if i in transforms:
            k,T=j,transforms[i]@H
        else:
            k,T=i,transforms[j]@np.linalg.inv(H)
        if not np.isfinite(T).all() or abs(T[2,2])<1e-12:
            raise ValueError("Unstable panorama transform")
        transforms[k]=T/T[2,2]
    return [transforms[i] for i in range(len(images))],edges


def composite(views, transforms, workdir, max_mp=48, tile=512):
    """views: paths to float radiance and uint8 coverage .npy arrays."""
    arrays=[(np.load(a,mmap_mode="r"),np.load(b,mmap_mode="r")) for a,b in views]
    boxes=[bounds(H,(im.shape[1],im.shape[0])) for (im,_),H in zip(arrays,transforms)]
    lo=np.min([a for a,b in boxes],axis=0)
    hi=np.max([b for a,b in boxes],axis=0)
    w,h=map(int,hi-lo)
    if w<=0 or h<=0 or w*h>max_mp*1e6 or max(w,h)>=32767:
        raise ValueError(f"Canvas {w}x{h} exceeds planar configured limits; no rescaling")
    if shutil.disk_usage(workdir).free < w*h*14+64*1024*1024:
        raise ValueError("Insufficient disk space for output and coverage")
    out=np.lib.format.open_memmap(Path(workdir)/"panorama.npy",mode="w+",dtype=np.float32,shape=(h,w,3))
    coverage=np.lib.format.open_memmap(Path(workdir)/"coverage.npy",mode="w+",dtype=np.uint8,shape=(h,w))
    # Feather in source coordinates; disk-backed weights avoid full-canvas warps.
    weights=[]
    for i,(_,mask) in enumerate(arrays):
        dist=cv.distanceTransform(np.pad((mask>0).astype(np.uint8),1),cv.DIST_L2,3)[1:-1,1:-1]
        dist=np.minimum(dist/64.,1.).astype(np.float32)
        p=Path(workdir)/f"weight-{i}.npy"
        np.save(p,dist)
        weights.append(np.load(p,mmap_mode="r"))
        del dist
    for y in range(0,h,tile):
        for x in range(0,w,tile):
            tw,th=min(tile,w-x),min(tile,h-y)
            a=np.array([x,y])+lo
            b=a+[tw,th]
            num=np.zeros((th,tw,3),np.float32)
            den=np.zeros((th,tw),np.float32)
            shift=np.array([[1.,0.,-float(a[0])],[0.,1.,-float(a[1])],[0.,0.,1.]])
            for (im,mask),weight,H,(v0,v1) in zip(arrays,weights,transforms,boxes):
                if np.any(v1<=a) or np.any(v0>=b):
                    continue
                T=shift@H
                valid=cv.warpPerspective(mask,T,(tw,th),flags=cv.INTER_NEAREST)>0
                wt=cv.warpPerspective(weight,T,(tw,th),flags=cv.INTER_LINEAR)*valid
                radiance=cv.warpPerspective(im,T,(tw,th),flags=cv.INTER_LINEAR,
                                            borderMode=cv.BORDER_REPLICATE)
                num+=radiance*wt[...,None]
                den+=wt
            out[y:y+th,x:x+tw]=num/np.maximum(den,1e-12)[...,None]
            coverage[y:y+th,x:x+tw]=(den>0).astype(np.uint8)*255
    out.flush()
    coverage.flush()
    return out,coverage,{"width":w,"height":h,"coverage_fraction":float(np.count_nonzero(coverage)/coverage.size)}
