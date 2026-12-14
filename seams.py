"""Low-resolution graph-cut seams; expanded masks feed float feather blending."""
from pathlib import Path
import progress
import cv2 as cv
import numpy as np

from hdrer import bounds


def optimize(files,features,transforms,workspace,limit=1800):
    if len(files)<2:
        return files,{"mode":"single-view"}
    boxes=[bounds(H,f[3]) for H,f in zip(transforms,features)]
    lo=np.min([a for a,b in boxes],axis=0)
    hi=np.max([b for a,b in boxes],axis=0)
    scale=min(1.,limit/max(hi-lo))
    P=np.array([[scale,0,-scale*lo[0]],[0,scale,-scale*lo[1]],[0,0,1.]])
    images=[]; masks=[]; corners=[]; mappings=[]
    # Common luminance compression maintains cross-angle brightness differences.
    samples=[]
    for file in files:
        with np.load(file) as d:
            img,mask=d["hdr"],d["mask"]
            vals=img[::32,::32][mask[::32,::32]]
            if vals.size:
                samples.append(np.median(vals))
    key=max(float(np.median(samples)) if samples else 1.,1e-8)
    for i,(path,H,f) in enumerate(zip(files,transforms,features)):
        progress.update('Prepare seam optimization proxies',i,len(files),f'View {i+1}')
        T=P@H
        a,b=bounds(T,f[3])
        w,h=map(int,b-a)
        if min(w,h)<2 or max(w,h)>limit*2:
            raise ValueError("Invalid seam proxy bounds")
        M=np.array([[1.,0.,-float(a[0])],[0.,1.,-float(a[1])],[0.,0.,1.]])@T
        with np.load(path) as d:
            img,mask=d["hdr"],d["mask"].astype(np.float32)
        coverage=cv.warpPerspective(mask,M,(w,h))
        color=cv.warpPerspective(img*mask[...,None],M,(w,h))
        color/=np.maximum(coverage,1e-8)[...,None]
        proxy=np.log1p(np.maximum(color,0)/key)
        proxy=np.clip(proxy*64,0,255).astype(np.float32)
        images.append(cv.UMat(proxy))
        masks.append(cv.UMat((coverage>.99).astype(np.uint8)*255))
        corners.append(tuple(map(int,a)))
        mappings.append(M)
    finder=cv.detail_GraphCutSeamFinder("COST_COLOR_GRAD")
    progress.update('Optimize graph-cut seams',detail='Solving overlap boundaries')
    result=finder.find(images,corners,masks)
    if result is not None:
        masks=result
    output=[]
    for i,(path,M,seam) in enumerate(zip(files,mappings,masks)):
        progress.update('Apply seam masks',i,len(files),f'View {i+1}')
        selected=seam.get() if hasattr(seam,"get") else seam
        # Restore a narrow overlap for soft blending rather than a hard seam.
        radius=max(1,round(32*scale))
        selected=cv.dilate(selected,cv.getStructuringElement(cv.MORPH_ELLIPSE,(radius*2+1,radius*2+1)))
        with np.load(path) as d:
            img,valid=d["hdr"],d["mask"]
        h,w=valid.shape
        back=cv.warpPerspective(selected,np.linalg.inv(M),(w,h),flags=cv.INTER_NEAREST)>0
        mask=valid & back
        if not mask.any():
            raise ValueError("Graph cut removed an entire source view")
        dst=Path(workspace)/f"seam-{i}.npz"
        np.savez(dst,hdr=img,mask=mask)
        output.append(dst)
    return output,{"mode":"graph-cut-color-gradient","proxy_scale":float(scale),
                   "transition":"expanded seam masks + float feather"}
