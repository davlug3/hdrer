"""Canvas limits and opt-in output scaling; bracket radiance is unchanged."""
import math
import os
import numpy as np
import progress

MAX_SIDE=32766


def validate(w,h,max_mp,label="Panorama"):
    if min(w,h)<=0:
        raise ValueError(f"{label} geometry produced an invalid {w} × {h} canvas")
    mp=w*h/1e6
    reasons=[]
    if max(w,h)>MAX_SIDE:reasons.append(f"maximum side {MAX_SIDE:,} pixels")
    if mp>max_mp:reasons.append(f"configured output limit {max_mp:g} MP")
    if reasons:
        raise ValueError(f"{label} canvas {w:,} × {h:,} pixels ({mp:.1f} MP) exceeds "
                         + " and ".join(reasons)
                         + ". Check projection/geometry or explicitly choose a smaller output. No silent rescaling.")


def planar_bounds(features,transforms):
    from hdrer import bounds
    boxes=[bounds(H,f[3]) for H,f in zip(transforms,features)]
    lo=np.min([a for a,b in boxes],axis=0)
    hi=np.max([b for a,b in boxes],axis=0)
    w,h=map(int,hi-lo)
    return boxes,lo,hi,w,h


def prepare_planar(features,transforms,max_mp,label):
    boxes,lo,hi,w,h=planar_bounds(features,transforms)
    if min(w,h)>0 and (max(w,h)>MAX_SIDE or w*h>max_mp*1e6) and os.environ.get("HDRER_FIT_OUTPUT")=="1":
        # Keep the image coordinate origin near zero; account for integer
        # bounding-box rounding and never enlarge the original solution.
        scale=min((MAX_SIDE-2)/max(w,h),math.sqrt(max_mp*1e6/(w*h)))*.999
        if not math.isfinite(scale) or scale<=0:validate(w,h,max_mp,label)
        original=(w,h)
        T=np.array([[scale,0,-scale*lo[0]],[0,scale,-scale*lo[1]],[0,0,1.]])
        transforms=[T@H for H in transforms]
        boxes,lo,hi,w,h=planar_bounds(features,transforms)
        validate(w,h,max_mp,label)
        detail=f"Explicit fit: {original[0]:,} × {original[1]:,} → {w:,} × {h:,} pixels ({scale:.3f} scale)"
        progress.update("Fit output canvas",detail=detail)
        print(detail,flush=True)
    validate(w,h,max_mp,label)
    return transforms,boxes,lo,hi,w,h
