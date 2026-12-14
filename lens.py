"""Explicit Brown-Conrady lens profile applied to merged radiance and geometry proxies.

Profiles must come from calibration, not guessed device defaults. Correction
does not claim to undo distortion in the preceding handheld bracket alignment.
"""
import json
from pathlib import Path

import cv2 as cv
import numpy as np


def load(path,records):
    p=json.loads(Path(path).read_text())
    for name in ("Make","Model"):
        if not isinstance(p.get(name),str) or not p[name]:
            raise ValueError("Lens profile must specify camera Make and Model")
    for r in records:
        for key in ("Make","Model","LensModel","FocalLength"):
            if key in p and r["tags"].get(key)!=p[key]:
                raise ValueError(f"Lens profile {key} does not match {r['path']}")
    size=p.get("size")
    if not isinstance(size,list) or len(size)!=2 or any(type(x) is not int or x<2 for x in size):
        raise ValueError("Lens profile requires native [width,height]")
    K=np.asarray(p["K"],np.float64)
    distortion=np.asarray(p["distortion"],np.float64)
    ca=np.asarray(p.get("ca_radial_bgr",[0,0,0]),np.float64)
    vig=np.asarray(p.get("vignette_gain",[0,0]),np.float64)
    if (K.shape!=(3,3) or distortion.shape!=(5,) or ca.shape!=(3,) or vig.shape!=(2,)
        or not all(np.isfinite(x).all() for x in (K,distortion,ca,vig))
        or min(K[0,0],K[1,1])<=0 or not np.allclose(K[2],[0,0,1])
        or abs(K[0,1])>1e-8 or abs(K[1,0])>1e-8):
        raise ValueError("Invalid calibrated lens parameters")
    if np.max(np.abs(ca))>.2 or np.max(np.abs(distortion))>3 or np.max(np.abs(vig))>10:
        raise ValueError("Implausible lens profile coefficients")
    return {"size":size,"K":K,"distortion":distortion,"ca":ca,"vig":vig}


def correct(hdr,mask,reference,profile):
    h,w=mask.shape
    if [w,h]!=profile["size"] or hdr.shape!=(h,w,3) or reference.shape!=hdr.shape:
        raise ValueError("Lens calibration size/orientation mismatch")
    K=profile["K"]
    fx,fy,cx,cy=K[0,0],K[1,1],K[0,2],K[1,2]
    k1,k2,p1,p2,k3=profile["distortion"]
    valid=np.zeros((h,w),bool)
    output=np.zeros_like(hdr)
    proxy=np.zeros_like(reference)
    maskf=mask.astype(np.float32)
    for y in range(0,h,128):
        end=min(y+128,h)
        sl=slice(y,end)
        yy,xx=np.mgrid[y:end,:w].astype(np.float32)
        x=(xx-cx)/fx; z=(yy-cy)/fy
        r2=x*x+z*z
        radial=1+k1*r2+k2*r2*r2+k3*r2*r2*r2
        bx=x*radial+2*p1*x*z+p2*(r2+2*x*x)
        by=z*radial+p1*(r2+2*z*z)+2*p2*x*z
        good=np.ones(xx.shape,bool)
        for c in range(3):
            factor=1+profile["ca"][c]*r2
            mx=(fx*bx*factor+cx).astype(np.float32)
            my=(fy*by*factor+cy).astype(np.float32)
            cov=cv.remap(maskf,mx,my,cv.INTER_LINEAR)
            v=(cov>.999)&(mx>=0)&(mx<w-1)&(my>=0)&(my<h-1)
            good&=v
            value=cv.remap(hdr[:,:,c],mx,my,cv.INTER_LINEAR)
            source_r2=((mx-cx)/fx)**2+((my-cy)/fy)**2
            a,b=profile["vig"]
            gain=1+a*source_r2+b*source_r2**2
            if np.any((gain[v]<=0)|(gain[v]>8)):
                raise ValueError("Vignetting profile has nonphysical gain")
            output[sl,:,c]=value*gain
            proxy[sl,:,c]=cv.remap(reference[:,:,c],mx,my,cv.INTER_LINEAR)
        valid[sl]=good
        output[sl][~good]=0
        proxy[sl][~good]=0
    if valid.mean()<.5 or not np.isfinite(output).all():
        raise ValueError("Lens correction has insufficient valid coverage")
    return output,valid,proxy,{"valid_fraction":float(valid.mean()),
        "model":"calibrated-brown-conrady","vignetting":"linear-gain"}
