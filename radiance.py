"""Scene-relative radiance merge for compatible 8-bit camera exposures."""
import cv2 as cv
import numpy as np


def calibrate(aligned, times):
    if len(aligned)<2:
        raise ValueError("Calibration needs at least two aligned exposures")
    common=np.logical_and.reduce([mask for _,_,mask,_ in aligned])
    # Select pixels across the common valid area, never padded borders.
    ys,xs=np.where(common)
    if len(ys)<1024:
        raise ValueError("Insufficient common pixels for response calibration")
    rng=np.random.default_rng(42)
    ids=rng.choice(len(ys), min(16384,len(ys)), replace=False)
    samples=[im[ys[ids],xs[ids]].reshape(1,-1,3).copy() for _,im,_,_ in aligned]
    t=np.asarray([times[i] for i,_,_,_ in aligned],np.float32)
    crf=cv.createCalibrateDebevec(256,20.,True).process(samples,t)
    if crf.shape!=(256,1,3) or not np.isfinite(crf).all() or np.any(crf<=0):
        raise ValueError("Invalid calibrated response")
    # Grossly non-monotonic curves imply unsuitable samples or processing.
    if np.mean(np.diff(crf[:,0,:],axis=0)<0)>.15:
        raise ValueError("Unreliable non-monotonic camera response")
    return np.maximum.accumulate(crf,axis=0)


def merge(aligned,times,crf,reference,ghost_stops=0.75):
    """Weighted log-radiance reconstruction; select coherent reference regions."""
    lut=crf[:,0,:]
    ordered=sorted(aligned,key=lambda x:x[0]!=reference)
    h,w=ordered[0][1].shape[:2]
    numerator=np.zeros((h,w,3),np.float32)
    denominator=np.zeros_like(numerator)
    fallback=np.zeros_like(numerator)
    fallback_score=np.full((h,w),-1.,np.float32)
    anchor=np.zeros_like(numerator)
    anchor_score=np.zeros((h,w),np.float32)
    # Anchor uses a single exposure per pixel; prefer reference when usable.
    for i,im,mask,_ in ordered:
        values=np.stack([lut[im[:,:,c],c] for c in range(3)],axis=-1)/times[i]
        well=np.min(np.minimum(im,255-im),axis=2).astype(np.float32)*mask
        quality=well+(128. if i==reference else 0.)*(well>12)
        take=(quality>anchor_score)&(well>12)
        anchor[take]=values[take]
        anchor_score[take]=quality[take]
        # Keep a coherent source even where all exposures are clipped.
        quality2=well+(.01 if i==reference else 0.)
        take=mask&(quality2>fallback_score)
        fallback[take]=values[take]
        fallback_score[take]=quality2[take]
    motion=np.zeros((h,w),bool)
    for i,im,mask,_ in ordered:
        values=np.stack([lut[im[:,:,c],c] for c in range(3)],axis=-1)/times[i]
        weight=np.minimum(im,255-im).astype(np.float32)/127.
        weight*=mask[...,None]
        usable=(np.min(weight,axis=2)>.12)&(anchor_score>0)
        delta=np.max(np.abs(np.log2(np.maximum(values,1e-12))-
                            np.log2(np.maximum(anchor,1e-12))),axis=2)
        motion|=usable&(delta>ghost_stops)
        numerator+=np.log(np.maximum(values,1e-12))*weight
        denominator+=weight
    result=np.exp(numerator/np.maximum(denominator,1e-12))
    result=np.where(denominator>0,result,fallback)
    # Expand detected motion slightly; use a coherent source instead of ghosted average.
    motion=cv.dilate(motion.astype(np.uint8),np.ones((5,5),np.uint8))>0
    use=motion&(anchor_score>0)
    result[use]=anchor[use]
    coverage=fallback_score>=0
    result[~coverage]=0
    if not np.isfinite(result).all():
        raise ValueError("Invalid merged radiance")
    return result.astype(np.float32),coverage,{"motion_fraction":float(use.mean()),
        "coverage_fraction":float(coverage.mean()),"exposure_count":len(aligned),
        "unrecoverable_channel_fraction":float(np.mean((denominator==0)&coverage[...,None]))}
