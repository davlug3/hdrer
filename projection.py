"""Rotational camera graph with global bundle adjustment and float HDR warping.

Partial spherical/cylindrical panoramas only; 360 seam closure and parallax
compensation are not implemented. OpenCV detail API capability is checked at runtime.
"""
import math
import os
from pathlib import Path
import shutil

import progress
import live_preview
import cv2 as cv
import numpy as np


class GeometryError(ValueError):
    """Rotational camera estimation rejected; a different projection may help."""


def solve(images, sizes, mode, level=False):
    locked=os.environ.get("HDRER_FOCAL_RATIO")
    if locked is not None:
        try:
            import rotation_recovery
            from focal_calibration import check_ratio
            ratio=check_ratio(float(locked))
            progress.update("Solve with calibrated focal length",detail=f"Fixed focal / image diagonal: {ratio:.4f}")
            return rotation_recovery.solve(images,sizes,mode,level,ratio=ratio,locked=True)
        except (ValueError,cv.error,np.linalg.LinAlgError,AttributeError) as exc:
            if isinstance(exc,cv.error) and getattr(exc,"code",None)==-4:raise
            raise GeometryError(f"Rotational geometry: fixed focal length rejected: {exc}") from exc
    try:
        solution=_solve(images,sizes,mode,level)
        ratios=[f/math.hypot(*size) for f,size in zip(solution[-1]["focal_lengths_px"],sizes)]
        if max(ratios)/min(ratios)>1.30:
            raise ValueError("Inconsistent focal lengths for a fixed-lens panorama")
        return solution
    except (cv.error,ValueError,np.linalg.LinAlgError) as exc:
        if isinstance(exc,cv.error) and getattr(exc,"code",None)==-4:raise
        reason=str(exc)
        progress.update("Recover rotational geometry",detail=reason)
        print(f"Rotational solver rejected: {reason}. Trying shared-focal rotation recovery.",flush=True)
        try:
            import rotation_recovery
            solution=rotation_recovery.solve(images,sizes,mode,level)
            solution[-1]["initial_solver_rejection"]=reason
            return solution
        except (ValueError,cv.error,np.linalg.LinAlgError,AttributeError) as retry:
            if isinstance(retry,cv.error) and getattr(retry,"code",None)==-4:raise
            raise GeometryError(f"Rotational geometry: {reason}; shared-focal recovery rejected: {retry}") from retry


def _solve(images, sizes, mode, level=False):
    if len(images)<2 or len(images)!=len(sizes):
        raise ValueError("Rotational projection requires at least two views")
    if mode not in ("spherical","cylindrical"):
        raise ValueError("Unknown rotational projection")
    detail=getattr(cv,"detail",None)
    required=("computeImageFeatures2","BestOf2NearestMatcher_create","HomographyBasedEstimator","BundleAdjusterRay")
    if not hasattr(cv,"PyRotationWarper") or any(not hasattr(detail,name) for name in required):
        raise ValueError("Rotational projection is unavailable in this OpenCV build. Select Planar projection.")
    finder=cv.SIFT_create(nfeatures=4000)
    features=[]
    for i,im in enumerate(images):
        progress.update("Extract rotational camera features",i,len(images),f"View {i+1} of {len(images)}")
        features.append(cv.detail.computeImageFeatures2(finder,im))
    # OpenCV's default upper confidence cutoff can suppress very strong matches.
    try:
        matcher=cv.detail.BestOf2NearestMatcher_create(False,.3,6,6,10.)
    except (TypeError,cv.error):
        matcher=cv.detail.BestOf2NearestMatcher_create(False,.3)
    progress.update('Match overlapping camera views',detail=f'{len(images)} views')
    pairs=matcher.apply2(features)
    matcher.collectGarbage()
    edges=[(m.src_img_idx,m.dst_img_idx) for m in pairs
           if m.src_img_idx>=0 and m.dst_img_idx>=0 and m.confidence>.3 and m.num_inliers>=15]
    seen={0}
    while True:
        expanded=seen|{j for i,j in edges if i in seen}|{i for i,j in edges if j in seen}
        if expanded==seen:
            break
        seen=expanded
    if len(seen)!=len(images):
        raise ValueError("Disconnected rotational camera graph")
    progress.update('Initialize camera orientations',detail=f'{len(edges)//2} verified overlap edges')
    ok,cameras=cv.detail.HomographyBasedEstimator().apply(features,pairs,None)
    if not ok:
        raise ValueError("Camera initialization failed")
    for camera in cameras:
        camera.R=camera.R.astype(np.float32)
    adjust=cv.detail.BundleAdjusterRay()
    adjust.setConfThresh(.3)
    refinement=np.zeros((3,3),np.uint8)
    refinement[0,0]=1
    adjust.setRefinementMask(refinement)
    progress.update('Optimize camera focal lengths and orientations',detail='Global bundle adjustment')
    ok,cameras=adjust.apply(features,pairs,cameras)
    if not ok:
        raise ValueError("Global camera bundle adjustment failed")
    rotations=[c.R.astype(np.float32) for c in cameras]
    if level:
        rotations=cv.detail.waveCorrect(rotations,cv.detail.WAVE_CORRECT_HORIZ)
    intrinsics=[]
    focals=[]
    for i,(camera,im,(w,h),R) in enumerate(zip(cameras,images,sizes,rotations)):
        K=camera.K().astype(np.float32)
        K[0,:]*=w/im.shape[1]
        K[1,:]*=h/im.shape[0]
        if not np.isfinite(K).all() or not np.isfinite(R).all() or not .15*w<K[0,0]<20*w:
            raise ValueError(f"Implausible camera focal length or rotation in view {i+1}: "
                             f"focal={K[0,0]:.3g}px, width={w}px, "
                             f"finite_rotation={bool(np.isfinite(R).all())}; expected focal between "
                             f"{.15*w:.0f} and {20*w:.0f}px")
        intrinsics.append(K)
        focals.append(float(K[0,0]))
    scale=float(np.median(focals))
    warper=cv.PyRotationWarper(mode,scale)
    rois=[warper.warpRoi(size,K,R) for size,K,R in zip(sizes,intrinsics,rotations)]
    return warper,intrinsics,rotations,rois,{"mode":mode,"bundle_adjusted":True,
        "warp_scale":scale,"verified_edges":len(edges)//2,"focal_lengths_px":focals,
        "horizon_leveling":bool(level)}


def compose(files,solution,max_mp,workspace,seam_mode='feather',tile_size=512,blend_mode='feather',bands=4):
    warper,Ks,Rs,rois,info=solution
    lo=np.min([[x,y] for x,y,w,h in rois],axis=0)
    hi=np.max([[x+w,y+h] for x,y,w,h in rois],axis=0)
    w,h=map(int,hi-lo)
    from canvas_limits import validate
    validate(w,h,max_mp,"Rotational panorama")
    progress.update("Validate output canvas",detail=f"{w:,} × {h:,} pixels ({w*h/1e6:.1f} MP)")
    if shutil.disk_usage(workspace).free<w*h*29:
        raise ValueError("Insufficient working disk space")
    root=Path(workspace)
    if seam_mode=="graphcut" or blend_mode=="multiband":
        import seams
        import tiles
        projected=[]; features=[]; transforms=[]
        if shutil.disk_usage(root).free < sum(rw*rh*26 for x,y,rw,rh in rois)+w*h*29:
            raise ValueError("Insufficient working disk for rotational seams")
        for i,(file,K,R) in enumerate(zip(files,Ks,Rs)):
            progress.update('Project rotational panorama views',i,len(files),f'View {i+1}')
            with np.load(file) as data:
                im,mask=data["hdr"],data["mask"].astype(np.float32)
            xy,cov=warper.warp(mask,K,R,cv.INTER_LINEAR,cv.BORDER_CONSTANT)
            xy2,col=warper.warp(im*mask[...,None],K,R,cv.INTER_LINEAR,cv.BORDER_CONSTANT)
            if xy!=xy2 or cov.shape!=col.shape[:2]:
                raise ValueError("Projection mask and color mismatch")
            col/=np.maximum(cov,1e-8)[...,None]
            valid=cov>.99
            live_preview.publish(col,f'Rotational projection · view {i+1}/{len(files)}',mask=valid,linear=True)
            path=root/f"rotation-seam-{i}.npz"
            np.savez(path,hdr=col,mask=valid)
            projected.append(path)
            rh,rw=valid.shape
            features.append((None,None,None,(rw,rh)))
            transforms.append(np.array([[1.,0.,xy[0]],[0.,1.,xy[1]],[0.,0.,1.]]))
        if seam_mode=="graphcut":
            try:
                projected,info["seams"]=seams.optimize(projected,features,transforms,root)
            except (ValueError,cv.error,MemoryError) as exc:
                info["seams"]={"mode":"feather-fallback","reason":str(exc)}
        if blend_mode=="multiband":
            import multiband
            return multiband.compose(projected,features,transforms,max_mp,root,tile=tile_size,levels=bands)
        return tiles.compose(projected,features,transforms,max_mp,root,tile=tile_size)
    accum=np.memmap(root/"projection-sum.f32",dtype=np.float32,mode="w+",shape=(h,w,3))
    weights=np.memmap(root/"projection-weight.f32",dtype=np.float32,mode="w+",shape=(h,w))
    accum[:]=0
    weights[:]=0
    for i,(file,K,R) in enumerate(zip(files,Ks,Rs)):
        progress.update('Warp rotational panorama views',i,len(files),f'View {i+1}')
        with np.load(file) as data:
            im,mask=data["hdr"],data["mask"].astype(np.float32)
        xy,coverage=warper.warp(mask,K,R,cv.INTER_LINEAR,cv.BORDER_CONSTANT)
        xy2,color=warper.warp(im*mask[...,None],K,R,cv.INTER_LINEAR,cv.BORDER_CONSTANT)
        if xy!=xy2 or coverage.shape!=color.shape[:2]:
            raise ValueError("Projection mask and color mismatch")
        color/=np.maximum(coverage,1e-8)[...,None]
        valid=(coverage>.99).astype(np.uint8)
        dist=cv.distanceTransform(np.pad(valid,1),cv.DIST_L2,3)[1:-1,1:-1]
        weight=np.minimum(dist/64.,1.)
        x,y=map(int,np.array(xy)-lo)
        rh,rw=weight.shape
        if min(x,y)<0 or x+rw>w or y+rh>h:
            raise ValueError("Projection exceeded estimated bounds")
        accum[y:y+rh,x:x+rw]+=color*weight[...,None]
        weights[y:y+rh,x:x+rw]+=weight
    output=np.memmap(root/"projection-output.f32",dtype=np.float32,mode="w+",shape=(h,w,3))
    mask=np.memmap(root/"projection-mask.bool",dtype=np.bool_,mode="w+",shape=(h,w))
    for y in range(0,h,256):
        progress.update('Normalize rotational panorama',y,h,'Canvas rows')
        rows=slice(y,min(y+256,h))
        output[rows]=accum[rows]/np.maximum(weights[rows],1e-12)[...,None]
        mask[rows]=weights[rows]>0
        live_preview.publish(output,'Panorama · rotational blending',f'{rows.stop}/{h} canvas rows finished',mask=mask,linear=True,rows=rows.stop)
    live_preview.publish(output,'Panorama · blend complete',mask=mask,linear=True,force=True)
    output.flush()
    mask.flush()
    return output,mask
