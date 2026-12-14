"""Constrained residual optical flow; reject uncertain or non-improving warps."""
import cv2 as cv
import numpy as np


def refine(source,target,valid,limit=900):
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
        return source,valid,{"local_refinement":"not-beneficial"}
    # Smooth trusted residuals; uncertain pixels retain the global registration.
    weight=cv.GaussianBlur(good.astype(np.float32),(0,0),2)
    for c in range(2):
        f[...,c]=cv.GaussianBlur(f[...,c]*good,(0,0),2)/np.maximum(weight,1e-5)
        f[...,c]*=np.clip((weight-.65)/.3,0,1)
    flow=cv.resize(f,(w,h),interpolation=cv.INTER_LINEAR)
    flow[...,0]*=w/sw
    flow[...,1]*=h/sh
    yy,xx=np.mgrid[:h,:w].astype(np.float32)
    mx,my=xx+flow[...,0],yy+flow[...,1]
    warped=cv.remap(source,mx,my,cv.INTER_LINEAR)
    mask=cv.remap(valid.astype(np.float32),mx,my,cv.INTER_LINEAR)>.999
    return warped,mask,{"local_refinement":"accepted","trusted_proxy_fraction":float(good.mean()),
                       "proxy_error_before":float(before[support].mean()),
                       "proxy_error_after":float(after[support].mean())}
