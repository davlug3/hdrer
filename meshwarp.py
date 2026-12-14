"""Piecewise bilinear residual mesh for globally registered handheld stacks.

Uses independently verified overlapping patch translations; unsupported nodes
fall back to the global alignment. No inferred pixels or unconstrained warps.
"""
import progress
import cv2 as cv
import numpy as np


def _signal(im):
    g=cv.cvtColor(im,cv.COLOR_BGR2GRAY).astype(np.float32)
    return g-cv.GaussianBlur(g,(0,0),2.)


def _corr(a,b,mask):
    x,y=a[mask],b[mask]
    if len(x)<64 or min(x.std(),y.std())<1.5:return -1.
    x=x-x.mean();y=y-y.mean()
    return float(np.dot(x,y)/max(np.linalg.norm(x)*np.linalg.norm(y),1e-8))


def field(source,target,valid,limit=900):
    if not hasattr(cv,"phaseCorrelate"):return None,{"mesh_refinement":"unavailable"}
    h,w=valid.shape
    scale=min(1.,limit/max(h,w))
    sw,sh=max(1,round(w*scale)),max(1,round(h*scale))
    if min(sw,sh)<100:return None,{"mesh_refinement":"proxy-too-small"}
    def small(im):return cv.resize(im,(sw,sh),interpolation=cv.INTER_AREA)
    a,b=_signal(small(target)),_signal(small(source))
    m=cv.resize(valid.astype(np.uint8),(sw,sh),interpolation=cv.INTER_NEAREST)>0
    # Overlapping 64x64 patches, uniformly spaced controls including edges.
    radius=32
    nx=max(3,int(np.ceil((sw-1)/48))+1)
    ny=max(3,int(np.ceil((sh-1)/48))+1)
    xs=np.linspace(0,sw-1,nx);ys=np.linspace(0,sh-1,ny)
    grid=np.zeros((ny,nx,2),np.float32)
    trust=np.zeros((ny,nx),bool)
    win=cv.createHanningWindow((64,64),cv.CV_32F)
    for j,y in enumerate(ys):
        for i,x in enumerate(xs):
            cx,cy=int(round(x)),int(round(y))
            if cx<radius or cy<radius or cx+radius>sw or cy+radius>sh:continue
            sl=(slice(cy-radius,cy+radius),slice(cx-radius,cx+radius))
            mask=m[sl]
            if mask.mean()<.96:continue
            p,q=a[sl],b[sl]
            if min(p.std(),q.std())<2.:continue
            (dx,dy),response=cv.phaseCorrelate(p.copy(),q.copy(),win)
            if not np.isfinite([dx,dy,response]).all() or response<.28 or np.hypot(dx,dy)>7:continue
            # Validate on the central patch without the phase window.
            yy,xx=np.mgrid[:64,:64].astype(np.float32)
            shifted=cv.remap(q,xx+dx,yy+dy,cv.INTER_LINEAR)
            inner=np.zeros((64,64),bool);inner[10:-10,10:-10]=True
            old=_corr(p,q,inner);new=_corr(p,shifted,inner)
            if new<.5 or new<old+.035 or np.hypot(dx,dy)<.25:continue
            grid[j,i]=[dx,dy];trust[j,i]=True
    # Reject isolated controls and discontinuities (often moving foreground).
    coherent=trust.copy()
    for j,i in zip(*np.where(trust)):
        nearby=trust[max(0,j-1):j+2,max(0,i-1):i+2]
        vectors=grid[max(0,j-1):j+2,max(0,i-1):i+2][nearby]
        if len(vectors)<3 or np.sum(np.linalg.norm(vectors-grid[j,i],axis=1)<3.)<3:
            coherent[j,i]=False
    count=int(coherent.sum())
    if count<4:return None,{"mesh_refinement":"insufficient-coherent-controls","mesh_controls":count}
    # Zero displacement at unsupported vertices. Smooth interpolation tapers
    # towards globally aligned regions instead of extrapolating a local warp.
    grid[~coherent]=0
    if (np.max(np.abs(np.diff(grid,axis=0)))/(ys[1]-ys[0])>.25 or
        np.max(np.abs(np.diff(grid,axis=1)))/(xs[1]-xs[0])>.25):
        return None,{"mesh_refinement":"excessive-mesh-strain","mesh_controls":count}
    yy,xx=np.mgrid[:sh,:sw].astype(np.float32)
    dense=cv.remap(grid,xx*(nx-1)/max(1,sw-1),yy*(ny-1)/max(1,sh-1),
                   cv.INTER_LINEAR,borderMode=cv.BORDER_REPLICATE)
    corrected=cv.remap(b,xx+dense[...,0],yy+dense[...,1],cv.INTER_LINEAR)
    common=m&(cv.remap(m.astype(np.uint8),xx+dense[...,0],yy+dense[...,1],cv.INTER_NEAREST)>0)
    active=common&(np.linalg.norm(dense,axis=2)>.35)
    if active.sum()<max(128,.03*m.sum()):
        return None,{"mesh_refinement":"insufficient-corrected-area","mesh_controls":count}
    before=_corr(a,b,active);after=_corr(a,corrected,active)
    global_before=_corr(a,b,common);global_after=_corr(a,corrected,common)
    if after<before+.025 or global_after<global_before-.005:
        return None,{"mesh_refinement":"not-beneficial","mesh_controls":count,
                     "mesh_correlation_before":before,"mesh_correlation_after":after}
    return grid,{"mesh_refinement":"accepted","mesh_controls":count,
                 "mesh_corrected_proxy_fraction":float(active.mean()),
                 "mesh_correlation_before":before,"mesh_correlation_after":after,
                 "mesh_proxy_size":[sw,sh]}


def refine(source,target,valid,payload=None,store=None):
    pixels=source if payload is None else payload
    if pixels.shape!=source.shape or valid.shape!=source.shape[:2]:
        raise ValueError("Mesh payload geometry mismatch")
    progress.update('Evaluate local mesh control points')
    grid,info=field(source,target,valid)
    if grid is None:return pixels,valid,info
    h,w=valid.shape
    sw,sh=info["mesh_proxy_size"];ny,nx=grid.shape[:2]
    if store:
        import frame_store
        rows=frame_store.strip_rows(w,80,store.budget)
        warped=store.array(pixels.shape,pixels.dtype);mask=store.array(valid.shape,np.bool_)
        v=store.array(valid.shape,np.uint8)
        for y in range(0,h,rows):v[y:y+rows]=valid[y:y+rows].astype(np.uint8)*255
    else:
        rows=128;warped=np.empty_like(pixels);mask=np.zeros_like(valid)
        v=valid.astype(np.uint8)*255
    for y in range(0,h,rows):
        end=min(y+rows,h)
        progress.update('Apply verified mesh correction',y,h,'Image rows')
        yy,xx=np.mgrid[y:end,:w].astype(np.float32)
        displacement=cv.remap(grid,xx*(nx-1)/max(1,w-1),yy*(ny-1)/max(1,h-1),
                              cv.INTER_LINEAR,borderMode=cv.BORDER_REPLICATE)
        mx=xx+displacement[...,0]*w/sw
        my=yy+displacement[...,1]*h/sh
        warped[y:end]=cv.remap(pixels,mx,my,cv.INTER_LINEAR)
        mask[y:end]=cv.remap(v,mx,my,cv.INTER_LINEAR)==255
    if mask.mean()<valid.mean()-.02:return pixels,valid,{"mesh_refinement":"coverage-fallback"}
    return warped,mask,info


def best(source,target,valid,payload=None,store=None):
    """Try mesh then guarded dense flow, never stack two residual resamplings."""
    pixels=source if payload is None else payload
    try:
        out,mask,info=refine(source,target,valid,payload=pixels,store=store)
    except (ValueError,cv.error,MemoryError) as exc:
        out,mask,info=pixels,valid,{"mesh_refinement":"global-fallback","mesh_reason":str(exc)}
    if info["mesh_refinement"]=="accepted":
        return out,mask,{**info,"local_refinement":"mesh"}
    import localwarp
    try:
        out,mask,details=localwarp.refine(source,target,valid,payload=pixels,store=store)
        if mask.mean()<valid.mean()-.02:
            return pixels,valid,{**info,"local_refinement":"coverage-fallback"}
        return out,mask,{**info,**details}
    except (ValueError,cv.error,MemoryError) as exc:
        return pixels,valid,{**info,"local_refinement":"global-fallback","local_reason":str(exc)}
