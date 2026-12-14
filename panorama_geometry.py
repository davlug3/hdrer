"""Conservative planar panorama graph. Never repair bad geometry by resizing."""
import math
import cv2 as cv
import numpy as np
import progress


def view_quality(H,size,target_size=None):
    w,h=size
    tw,th=target_size or size
    # Evaluate in normalized image coordinates, not raw pixels.
    N=np.diag([1./tw,1./th,1.])@H@np.diag([w,h,1.])
    grid=np.array([(x,y,1.) for y in (0.,.25,.5,.75,1.) for x in (0.,.25,.5,.75,1.)])
    mapped=grid@N.T
    z=mapped[:,2]
    if not np.isfinite(mapped).all() or not (np.all(z>0) or np.all(z<0)):
        raise ValueError("Perspective horizon crosses source image")
    if np.min(abs(z))<1e-10*np.max(abs(z)) or np.max(abs(z))/np.min(abs(z))>4:
        raise ValueError("Excessive projective stretching across source image")
    xy=mapped[:,:2]/z[:,None]
    singular=[]
    for (x,y),den in zip(xy,z):
        J=(N[:2,:2]-np.outer([x,y],N[2,:2]))/den
        if np.linalg.det(J)<=0:raise ValueError("Flipped or collapsed panorama view")
        singular.append(np.linalg.svd(J,compute_uv=False))
    s=np.asarray(singular)
    low=float(s[:,1].min());high=float(s[:,0].max())
    anisotropy=float(np.max(s[:,0]/s[:,1]))
    if low<.20 or high>5 or anisotropy>4 or high/low>12:
        raise ValueError(f"Excessive panorama distortion (local scale {low:.2f}–{high:.2f}, anisotropy {anisotropy:.2f})")
    return max(abs(math.log(low)),abs(math.log(high)))+math.log(anisotropy)


def match(a,b):
    from registration import mutual
    ka,da,sa,size_a=a
    kb,db,sb,size_b=b
    good=mutual(db,da,cv.NORM_L2,.78)
    if len(good)<16:raise ValueError("Insufficient matches")
    src=np.float32([kb[i].pt for i,j in good])
    dst=np.float32([ka[j].pt for i,j in good])
    H,mask=cv.findHomography(src,dst,cv.RANSAC,3.)
    if H is None or mask is None:raise ValueError("No homography")
    keep=mask.ravel().astype(bool)
    if keep.sum()<16 or keep.mean()<.5:raise ValueError("Insufficient inlier support")
    # Reject correspondences concentrated on a thin line or a tiny patch.
    fractions=[]
    for points,S,(w,h) in ((src,sb,size_b),(dst,sa,size_a)):
        area=float(cv.contourArea(cv.convexHull(points[keep])))
        fractions.append(area/(w*h*abs(np.linalg.det(S[:2,:2]))))
    if min(fractions)<.045:raise ValueError("Insufficient spatial match coverage")
    H=np.linalg.inv(sa)@H@sb
    view_quality(H,size_b,size_a)
    view_quality(np.linalg.inv(H),size_a,size_b)
    return H,float(min(fractions)*keep.mean()*min(1.,keep.sum()/80))


def rebase(transforms,sizes):
    """Find an actual camera reference that keeps every view well-conditioned."""
    candidates=[]
    for anchor,T in enumerate(transforms):
        try:
            inv=np.linalg.inv(T)
            moved=[inv@H for H in transforms]
            quality=[view_quality(H,size,sizes[anchor]) for H,size in zip(moved,sizes)]
            candidates.append((max(quality)+.25*float(np.mean(quality)),anchor,moved))
        except (ValueError,np.linalg.LinAlgError):
            continue
    if not candidates:
        raise ValueError("Planar geometry rejected: every reference view causes excessive perspective distortion. Try spherical or cylindrical projection.")
    _,anchor,moved=min(candidates,key=lambda v:v[0])
    return moved,anchor


def solve(features):
    n=len(features)
    if n==1:return [np.eye(3)],[],0
    sizes=[f[3] for f in features]
    edges=[]
    for i in range(n):
        for j in range(i+1,n):
            progress.update("Verify panorama overlap",detail=f"Views {i+1} and {j+1}")
            try:
                H,confidence=match(features[i],features[j])
                edges.append((confidence,i,j,H))
            except (ValueError,cv.error,np.linalg.LinAlgError,OverflowError):
                continue
    transforms={0:np.eye(3)}
    while len(transforms)<n:
        candidates=[e for e in edges if (e[1] in transforms)!=(e[2] in transforms)]
        if not candidates:raise ValueError("Planar geometry rejected: insufficient well-distributed, geometrically valid overlaps. Try spherical or cylindrical projection.")
        _,i,j,H=max(candidates,key=lambda e:e[0])
        if i in transforms:dest,T=j,transforms[i]@H
        else:dest,T=i,transforms[j]@np.linalg.inv(H)
        if not np.isfinite(T).all() or abs(T[2,2])<1e-12:raise ValueError("Unstable global panorama transform")
        transforms[dest]=T/T[2,2]
    transforms,anchor=rebase([transforms[i] for i in range(n)],sizes)
    loops=[]
    for _,i,j,H in edges:
        w,h=sizes[j]
        pts=np.float32([[[w/2,h/2],[w*.25,h*.25],[w*.75,h*.75],[w*.25,h*.75],[w*.75,h*.25]]])
        a=cv.perspectiveTransform(pts,transforms[i]@H)
        b=cv.perspectiveTransform(pts,transforms[j])
        err=float(np.max(np.linalg.norm(a-b,axis=2)))
        if not math.isfinite(err) or err>max(8,w*.02):
            raise ValueError(f"Planar geometry rejected: inconsistent overlap between views {i+1} and {j+1} ({err:.1f} px)")
        loops.append({"a":i,"b":j,"max_disagreement_px":err})
    progress.update("Select stable panorama reference",detail=f"View {anchor+1} of {n}; all views passed distortion checks")
    return transforms,loops,anchor
