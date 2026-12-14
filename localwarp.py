"""Constrained residual optical flow; reject uncertain or non-improving warps."""
import progress
import cv2 as cv
import numpy as np


def refine(source,target,valid,limit=900,payload=None,store=None):
    # A high-precision payload uses the same displacement as its proxy.
    if payload is not None and payload.shape!=source.shape:
        raise ValueError('Local warp payload geometry mismatch')
    pixels=source if payload is None else payload
    if not hasattr(cv,"calcOpticalFlowFarneback"):
        return pixels,valid,{"local_refinement":"unavailable"}
    h,w=valid.shape
    scale=min(1.,limit/max(h,w))
    sw,sh=max(1,round(w*scale)),max(1,round(h*scale))
    def gray(im):
        a=cv.resize(im,(sw,sh),interpolation=cv.INTER_AREA)
        a=cv.cvtColor(a,cv.COLOR_BGR2GRAY)
        return cv.createCLAHE(2.,(8,8)).apply(a)
    a,b=gray(target),gray(source)
    m=cv.resize(valid.astype(np.uint8),(sw,sh),interpolation=cv.INTER_NEAREST)>0
    # Flow from target coordinates to source sampling coordinates.
    progress.update('Estimate residual optical flow')
    f=cv.calcOpticalFlowFarneback(a,b,None,.5,3,21,4,7,1.5,0)
    back=cv.calcOpticalFlowFarneback(b,a,None,.5,3,21,4,7,1.5,0)
    yy,xx=np.mgrid[:sh,:sw].astype(np.float32)
    mx,my=xx+f[...,0],yy+f[...,1]
    reverse=cv.remap(back,mx,my,cv.INTER_LINEAR)
    fb=np.linalg.norm(f+reverse,axis=2)
    magnitude=np.linalg.norm(f,axis=2)
    good=m&(fb<1.0)&(magnitude<8)&(mx>=1)&(my>=1)&(mx<sw-2)&(my<sh-2)
    # Only accept coherent residual displacement, not arbitrary moving objects.
    for c in range(2):
        median=cv.medianBlur(f[...,c],5)
        good &= np.abs(f[...,c]-median)<1.25
    corrected=cv.remap(b,mx,my,cv.INTER_LINEAR)
    before=np.abs(a.astype(np.float32)-b)
    after=np.abs(a.astype(np.float32)-corrected)
    support=good&(before>5)
    if support.sum()<max(64,.02*m.sum()) or np.mean(after[support])>=.85*np.mean(before[support]):
        return pixels,valid,{"local_refinement":"not-beneficial"}
    # Smooth trusted residuals; uncertain pixels retain the global registration.
    weight=cv.GaussianBlur(good.astype(np.float32),(0,0),2)
    for c in range(2):
        f[...,c]=cv.GaussianBlur(f[...,c]*good,(0,0),2)/np.maximum(weight,1e-5)
        f[...,c]*=np.clip((weight-.65)/.3,0,1)
    if store:
        import frame_store
        rows=frame_store.strip_rows(w,80,store.budget)
        warped=store.array(pixels.shape,pixels.dtype);mask=store.array(valid.shape,np.bool_)
        valid_u8=store.array(valid.shape,np.uint8)
        for y in range(0,h,rows):valid_u8[y:y+rows]=valid[y:y+rows].astype(np.uint8)*255
    else:
        rows=256;warped=np.empty_like(pixels);mask=np.zeros_like(valid)
        valid_u8=valid.astype(np.uint8)*255
    # Evaluate the proxy displacement field in strips, not a full-frame float map.
    for y in range(0,h,rows):
        end=min(y+rows,h)
        progress.update('Apply residual optical flow',y,h,'Image rows')
        yy,xx=np.mgrid[y:end,:w].astype(np.float32)
        px=(xx+.5)*sw/w-.5
        py=(yy+.5)*sh/h-.5
        flow=cv.remap(f,px,py,cv.INTER_LINEAR,borderMode=cv.BORDER_REPLICATE)
        mx=xx+flow[...,0]*(w/sw)
        my=yy+flow[...,1]*(h/sh)
        warped[y:end]=cv.remap(pixels,mx,my,cv.INTER_LINEAR)
        mask[y:end]=cv.remap(valid_u8,mx,my,cv.INTER_LINEAR)==255
    return warped,mask,{"local_refinement":"accepted","trusted_proxy_fraction":float(good.mean()),
                       "proxy_error_before":float(before[support].mean()),
                       "proxy_error_after":float(after[support].mean())}
