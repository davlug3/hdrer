"""Fixed-lens rotational recovery using robust bearing-vector correspondences."""
import itertools
import json
import math
import os
from pathlib import Path
import cv2 as cv
import numpy as np
import progress


def metadata_ratio():
    """35mm equivalent focal length is a diagonal field-of-view approximation."""
    path=os.environ.get("HDRER_ANALYSIS_FILE")
    if not path:return None
    try:
        rows=json.loads(Path(path).read_text())["metadata"]
        tags=[r["tags"] for r in rows]
        identities={(t.get("Make"),t.get("Model"),t.get("LensModel"),t.get("FocalLength")) for t in tags}
        if not tags or len(identities)!=1 or not all(t.get("Make") and t.get("Model") for t in tags):return None
        values=np.array([float(t["FocalLengthIn35mmFormat"]) for t in tags])
        if not np.isfinite(values).all() or values.min()<8 or values.max()>300:return None
        if values.max()/values.min()>1.05:return None
        return float(np.median(values)/math.hypot(36,24))
    except (OSError,ValueError,KeyError,TypeError):return None


def rotation(M):
    u,_,v=np.linalg.svd(M)
    d=np.eye(3);d[2,2]=np.linalg.det(u@v)
    return u@d@v


def fit(a,b):
    """R maps rays in b to rays in a."""
    return rotation(a.T@b)


def bearings(points,shape,ratio):
    h,w=shape[:2]
    focal=ratio*math.hypot(w,h)
    rays=np.column_stack(((points[:,0]-w/2)/focal,(points[:,1]-h/2)/focal,np.ones(len(points))))
    return rays/np.linalg.norm(rays,axis=1,keepdims=True)


def residual(a,b,R):
    return np.degrees(np.arccos(np.clip(np.sum(a*(b@R.T),axis=1),-1,1)))


def robust(a,b):
    rng=np.random.default_rng(142)
    best=None
    for _ in range(64):
        ids=rng.choice(len(a),3,replace=False)
        R=fit(a[ids],b[ids])
        e=residual(a,b,R); keep=e<1.6
        score=(int(keep.sum()),-float(np.median(e)))
        if best is None or score>best[0]:best=(score,keep)
    keep=best[1]
    for _ in range(2):
        if keep.sum()<16 or keep.mean()<.45:raise ValueError("Insufficient rotational inliers")
        R=fit(a[keep],b[keep])
        e=residual(a,b,R);keep=e<1.6
    if keep.sum()<16 or keep.mean()<.45:raise ValueError("Insufficient rotational inliers")
    return R,keep,float(np.median(e[keep]))


def correspondences(images):
    from registration import rootsift,mutual
    finder=cv.SIFT_create(nfeatures=4000,contrastThreshold=.025)
    features=[]
    for i,im in enumerate(images):
        progress.update("Extract shared-focal features",i,len(images),f"View {i+1}")
        k,d=finder.detectAndCompute(im,None)
        features.append((k,rootsift(d)))
    result=[]
    for i,j in itertools.combinations(range(len(images)),2):
        ka,da=features[i];kb,db=features[j]
        good=mutual(da,db,cv.NORM_L2,.78) if da is not None and db is not None else []
        if len(good)<20:continue
        a=np.float64([ka[x].pt for x,y in good]);b=np.float64([kb[y].pt for x,y in good])
        # A valid edge needs spatial support on both images, not just a horizon line.
        if min(cv.contourArea(cv.convexHull(p.astype(np.float32)))/(images[k].shape[0]*images[k].shape[1]) for p,k in ((a,i),(b,j)))<.025:continue
        if len(a)>600:
            ids=np.linspace(0,len(a)-1,600,dtype=int);a,b=a[ids],b[ids]
        result.append((i,j,a,b))
    return result


def candidate(images,matches,ratio):
    edges=[]
    for i,j,pa,pb in matches:
        a=bearings(pa,images[i].shape,ratio);b=bearings(pb,images[j].shape,ratio)
        try:R,keep,error=robust(a,b)
        except ValueError:continue
        support=min(cv.contourArea(cv.convexHull(p[keep].astype(np.float32)))/(images[k].shape[0]*images[k].shape[1]) for p,k in ((pa,i),(pb,j)))
        if support<.025:continue
        edges.append((int(keep.sum())*support,i,j,R,a[keep],b[keep],error))
    n=len(images);Rs={0:np.eye(3)}
    while len(Rs)<n:
        options=[e for e in edges if (e[1] in Rs)!=(e[2] in Rs)]
        if not options:raise ValueError("Disconnected fixed-focal rotation graph")
        _,i,j,R,*_=max(options,key=lambda e:e[0])
        if i in Rs:Rs[j]=Rs[i]@R
        else:Rs[i]=Rs[j]@R.T
    # Chordal rotation averaging followed by independent overlap residual checks.
    for _ in range(20):
        next_R={0:np.eye(3)}
        for k in range(1,n):
            M=np.zeros((3,3))
            for weight,i,j,R,*_ in edges:
                if k==j:M+=weight*(Rs[i]@R)
                elif k==i:M+=weight*(Rs[j]@R.T)
            next_R[k]=rotation(M)
        Rs=next_R
    errors=[]
    for _,i,j,R,a,b,_ in edges:
        e=residual(a,b,Rs[i].T@Rs[j])
        if np.median(e)>1.5 or np.percentile(e,90)>3:
            raise ValueError("Inconsistent fixed-focal rotation loops")
        errors.extend(e.tolist())
    return [Rs[i].astype(np.float32) for i in range(n)],len(edges),float(np.median(errors)),sum(len(e[4]) for e in edges)


def solve(images,sizes,mode,level=False,ratio=None,locked=False):
    prior=metadata_ratio() if ratio is None else ratio
    if locked:
        if prior is None:raise ValueError("Locked focal length is missing")
        candidates=[prior]
    elif prior is None:
        # A bounded shared-focal search, not an arbitrary per-view focal clamp.
        candidates=[.35,.45,.55,.7,.85,1.05,1.3,1.65,2.1]
    else:candidates=[prior*x for x in (1.,.9,1.1,.8,1.2)]
    matches=correspondences(images)
    solutions=[]
    for k,r in enumerate(candidates):
        progress.update("Verify shared camera focal length",k,len(candidates),f"Focal / image diagonal: {r:.3f}")
        try:Rs,edges,error,inliers=candidate(images,matches,r)
        except (ValueError,np.linalg.LinAlgError):continue
        # Prefer supported low-error solutions and a modest metadata prior.
        score=error+.25*abs(math.log(r/prior)) if prior else error
        solutions.append((-edges,score,-inliers,r,Rs,error))
    if not solutions:raise ValueError("Shared-focal recovery found no consistent rotational solution")
    _,_,_,r,Rs,error=min(solutions,key=lambda s:s[:3])
    edges=-min(solutions,key=lambda s:s[:3])[0]
    if level:Rs=cv.detail.waveCorrect(Rs,cv.detail.WAVE_CORRECT_HORIZ)
    Ks=[];focals=[]
    for w,h in sizes:
        f=r*math.hypot(w,h);focals.append(f)
        Ks.append(np.array([[f,0,w/2],[0,f,h/2],[0,0,1]],np.float32))
    scale=float(np.median(focals))
    warper=cv.PyRotationWarper(mode,scale)
    rois=[warper.warpRoi(size,K,R) for size,K,R in zip(sizes,Ks,Rs)]
    progress.update("Shared-focal recovery accepted",detail=f"{edges} verified overlaps; median angular error {error:.2f} degrees")
    return warper,Ks,Rs,rois,{"mode":mode,"solver":"shared-focal-rotation-graph","bundle_adjusted":False,
        "warp_scale":scale,"verified_edges":edges,"focal_lengths_px":focals,"median_angular_error_deg":error,
        "focal_source":os.environ.get("HDRER_FOCAL_SOURCE","manual") if locked else "35mm-equivalent EXIF prior" if prior else "bounded shared-focal search",
        "focal_locked":locked,
        "horizon_leveling":bool(level)}
