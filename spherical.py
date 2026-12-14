"""Rotation-model camera estimation and float panorama warping."""
from pathlib import Path
import shutil

import cv2 as cv
import numpy as np


def estimate(images, confidence=.5):
    if len(images)<2:
        raise ValueError("Spherical projection needs at least two viewing angles")
    finder=cv.SIFT_create(nfeatures=4000)
    features=[cv.detail.computeImageFeatures2(finder,im) for im in images]
    matcher=cv.detail_BestOf2NearestMatcher(False,.3)
    try:
        matches=matcher.apply2(features)
    finally:
        matcher.collectGarbage()
    n=len(features)
    # No silent image deletion by leaveBiggestComponent.
    seen={0}
    while True:
        more={j for i in seen for j in range(n) if i!=j
              and matches[i*n+j].confidence>=confidence}
        if more<=seen:
            break
        seen|=more
    if len(seen)!=n:
        raise ValueError("Disconnected camera graph; cannot project all angles")
    ok,cameras=cv.detail_HomographyBasedEstimator().apply(features,matches,None)
    if not ok:
        raise ValueError("Camera estimation failed")
    for c in cameras:
        c.R=c.R.astype(np.float32)
    ba=cv.detail_BundleAdjusterRay()
    ba.setConfThresh(confidence)
    ba.setRefinementMask(np.ones((3,3),np.uint8))
    ok,cameras=ba.apply(features,matches,cameras)
    if not ok:
        raise ValueError("Global rotation bundle adjustment failed")
    if any(not np.isfinite(c.K()).all() or not np.isfinite(c.R).all()
           or c.focal<=0 or not np.allclose(c.R.T@c.R,np.eye(3),atol=.03) for c in cameras):
        raise ValueError("Invalid optimized camera parameters")
    rotations=cv.detail.waveCorrect([c.R.copy() for c in cameras],cv.detail.WAVE_CORRECT_HORIZ)
    for c,R in zip(cameras,rotations):
        c.R=R
    return cameras,{"camera_count":n,"connected":True,"bundle_adjustment":"ray",
                    "focal_proxy_px":[float(c.focal) for c in cameras]}


def project(files, proxies, scales, workdir, mode, max_mp):
    """Prewarp individual linear HDR views, not tone-mapped or integer proxies."""
    if mode not in ("spherical","cylindrical"):
        raise ValueError("Unsupported rotation projection")
    cameras,report=estimate(proxies)
    workdir=Path(workdir)
    # Per-image proxy scales convert estimated intrinsics to native pixels.
    Ks=[np.linalg.inv(S)@c.K() for S,c in zip(scales,cameras)]
    radius=float(np.median([K[0,0] for K in Ks]))
    if not np.isfinite(radius) or radius<=0:
        raise ValueError("Invalid projection scale")
    warper=cv.PyRotationWarper(mode,radius)
    rois=[]
    for path,K,c in zip(files,Ks,cameras):
        with np.load(path) as data:
            h,w=data["mask"].shape
        roi=warper.warpRoi((w,h),K.astype(np.float32),c.R)
        rois.append(roi)
    lo=np.min([[x,y] for x,y,w,h in rois],axis=0)
    hi=np.max([[x+w,y+h] for x,y,w,h in rois],axis=0)
    if np.any(hi<=lo) or np.prod((hi-lo).astype(float))>max_mp*1e6 or max(hi-lo)>=32767:
        raise ValueError("Projected canvas exceeds configured limits; no silent rescale")
    if shutil.disk_usage(workdir).free < sum(w*h*17 for x,y,w,h in rois):
        raise ValueError("Insufficient disk for projected HDR views")
    projected=[]; features=[]; transforms=[]
    for i,(path,K,c) in enumerate(zip(files,Ks,cameras)):
        with np.load(path) as data:
            hdr=data["hdr"].astype(np.float32,copy=False)
            mask=data["mask"].astype(np.float32)
        K=K.astype(np.float32)
        corner,coverage=warper.warp(mask,K,c.R,cv.INTER_LINEAR,cv.BORDER_CONSTANT)
        corner2,color=warper.warp(hdr*mask[...,None],K,c.R,cv.INTER_LINEAR,cv.BORDER_CONSTANT)
        if corner!=corner2 or color.shape[:2]!=coverage.shape:
            raise ValueError("Projected HDR and coverage mismatch")
        color/=np.maximum(coverage,1e-8)[...,None]
        valid=coverage>.99
        color[~valid]=0
        dest=workdir/f"projected-{i}.npz"
        np.savez(dest,hdr=color,mask=valid)
        projected.append(dest)
        h,w=valid.shape
        features.append((None,None,None,(w,h)))
        transforms.append(np.array([[1.,0.,corner[0]],[0.,1.,corner[1]],[0.,0.,1.]]))
    report.update(mode=mode,projection_scale=radius,
                  warning="Rotation model; strong parallax and 360 seam wrapping require further validation")
    return projected,features,transforms,report
