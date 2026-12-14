"""Best-effort handheld registration with verified fallback models."""
import progress
import cv2 as cv
import numpy as np


def proxy(im, limit=1400):
    h,w = im.shape[:2]
    scale = min(1., limit/max(h,w))
    small = cv.resize(im, (max(1,round(w*scale)),max(1,round(h*scale))),
                      interpolation=cv.INTER_AREA) if scale < 1 else im
    gray = cv.cvtColor(small, cv.COLOR_BGR2GRAY)
    gray = cv.createCLAHE(clipLimit=2., tileGridSize=(8,8)).apply(gray)
    return gray, np.diag([gray.shape[1]/w,gray.shape[0]/h,1.])


def score(im):
    gray,_ = proxy(im, 900)
    step=max(1,int(np.ceil(max(im.shape[:2])/900)))
    raw = cv.cvtColor(np.ascontiguousarray(im[::step,::step]),cv.COLOR_BGR2GRAY)
    valid = float(np.mean((raw>12)&(raw<243)))
    # Mild smoothing makes the sharpness score less sensitive to sensor noise.
    sharp = float(cv.Laplacian(cv.GaussianBlur(gray,(3,3),.6),cv.CV_32F).var())
    return np.log1p(sharp)*valid, {"sharpness":sharp,"usable_fraction":valid}


def choose_reference(images):
    return max(range(len(images)),key=lambda i:score(images[i])[0])


def rootsift(d):
    if d is None:return None
    return np.sqrt(d/np.maximum(d.sum(axis=1,keepdims=True),1e-12))


def mutual(da,db,norm,ratio=.78):
    if da is None or db is None or min(len(da),len(db))<2:return []
    matcher=cv.BFMatcher(norm)
    def good(x,y):
        return {p[0].queryIdx:p[0].trainIdx for p in matcher.knnMatch(x,y,k=2)
                if len(p)==2 and p[0].distance<ratio*p[1].distance}
    ab,ba=good(da,db),good(db,da)
    return [(i,j) for i,j in ab.items() if ba.get(j)==i]


def geometry_ok(H,a,b):
    if H is None or not np.isfinite(H).all() or abs(H[2,2])<1e-12:return False
    corners=np.float32([[0,0],[a.shape[1],0],[a.shape[1],a.shape[0]],[0,a.shape[0]]])
    den=corners@H[2,:2]+H[2,2]
    if not (np.all(den>1e-8) or np.all(den< -1e-8)):return False
    projected=cv.perspectiveTransform(corners[None],H)[0]
    if not np.isfinite(projected).all() or not cv.isContourConvex(projected):return False
    # Reject mirror flips and implausible area changes.
    area=cv.contourArea(projected,oriented=True)
    if not .65<=area/b.size<=1.5:return False
    target=np.float32([[0,0],[b.shape[1],0],[b.shape[1],b.shape[0]],[0,b.shape[0]]])
    overlap,_=cv.intersectConvexConvex(projected,target)
    return overlap/b.size>=.66 and overlap/area>=.62


def feature_estimate(a,b,detector="sift"):
    if detector=="sift":
        method=cv.SIFT_create(nfeatures=4000,contrastThreshold=.025)
        norm=cv.NORM_L2
    else:
        if hasattr(cv,"AKAZE_create"):
            method=cv.AKAZE_create(threshold=.0006)
        elif hasattr(cv,"ORB_create"):
            method=cv.ORB_create(nfeatures=4000)
            detector="orb"
        else:
            raise ValueError("No alternative binary feature detector available")
        norm=cv.NORM_HAMMING
    ka,da=method.detectAndCompute(a,None)
    kb,db=method.detectAndCompute(b,None)
    if detector=="sift":da,db=rootsift(da),rootsift(db)
    pairs=mutual(da,db,norm)
    if len(pairs)<16:raise ValueError("Insufficient mutual features")
    src=np.float32([ka[i].pt for i,j in pairs])
    dst=np.float32([kb[j].pt for i,j in pairs])
    models=[]
    for name,solver,penalty in (("similarity",cv.estimateAffinePartial2D,0.),
                                ("affine",cv.estimateAffine2D,.10)):
        H,mask=solver(src,dst,method=cv.RANSAC,ransacReprojThreshold=2.)
        if H is not None:models.append((name,np.vstack([H,[0,0,1]]),mask,penalty))
    H,mask=cv.findHomography(src,dst,cv.RANSAC,2.)
    models.append(("homography",H,mask,.20))
    candidates=[]
    for name,H,mask,penalty in models:
        if mask is None or not geometry_ok(H,a,b):continue
        keep=mask.ravel().astype(bool)
        if keep.sum()<14 or keep.mean()<.5:continue
        coverage=min(cv.contourArea(cv.convexHull(src[keep]))/a.size,
                     cv.contourArea(cv.convexHull(dst[keep]))/b.size)
        if coverage<.06:continue
        pred=cv.perspectiveTransform(src[None],H)[0]
        err=np.linalg.norm(pred-dst,axis=1)
        cost=float(np.mean(np.minimum(err,8.)))+penalty
        candidates.append((cost,H,{"model":name,"method":detector,"inliers":int(keep.sum()),
            "median_error_proxy_px":float(np.median(err[keep])),"feature_coverage":float(coverage)}))
    if not candidates:raise ValueError("No reliable feature transform")
    _,H,info=min(candidates,key=lambda x:x[0])
    return H,info


def agreement(a,b,H):
    """Independent spatial validation of a transform using high-pass correlation."""
    h,w=b.shape
    warped=cv.warpPerspective(a,H,(w,h),flags=cv.INTER_LINEAR)
    valid=cv.warpPerspective(np.ones(a.shape,np.uint8),H,(w,h),flags=cv.INTER_NEAREST)
    valid=cv.erode(valid,np.ones((7,7),np.uint8),borderType=cv.BORDER_CONSTANT,borderValue=0)>0
    def highpass(x):
        x=x.astype(np.float32)
        return x-cv.GaussianBlur(x,(0,0),2.)
    aa,bb=highpass(warped),highpass(b)
    scores=[]
    for ys in np.array_split(np.arange(h),4):
        for xs in np.array_split(np.arange(w),4):
            sl=np.ix_(ys,xs)
            m=valid[sl]
            if m.mean()<.5:continue
            x,y=aa[sl][m],bb[sl][m]
            if min(x.std(),y.std())<1.5:continue
            x=x-x.mean();y=y-y.mean()
            scores.append(float(np.dot(x,y)/max(np.linalg.norm(x)*np.linalg.norm(y),1e-8)))
    return (float(np.median(scores)) if scores else -1.,len(scores),
            sum(x>.35 for x in scores))


def phase_estimate(a,b):
    """Verified translation fallback for low-feature but textured scenes."""
    if not hasattr(cv,"phaseCorrelate"):raise ValueError("Phase correlation unavailable in this OpenCV build")
    if a.shape!=b.shape:raise ValueError("Translation fallback requires equal proxies")
    h,w=a.shape
    if min(h,w)<32:raise ValueError("Proxy too small")
    def signal(x):
        x=x.astype(np.float32)
        return x-cv.GaussianBlur(x,(0,0),2.)
    x,y=signal(a),signal(b)
    if min(x.std(),y.std())<1.5:raise ValueError("Insufficient texture")
    win=cv.createHanningWindow((w,h),cv.CV_32F)
    (dx,dy),response=cv.phaseCorrelate(x,y,win)
    H=np.array([[1.,0.,dx],[0.,1.,dy],[0.,0.,1.]])
    if response<.18 or not geometry_ok(H,a,b):raise ValueError("Unreliable phase shift")
    score,n,good=agreement(a,b,H)
    if n<6 or good<max(5,int(np.ceil(n*.7))) or score<.5:
        raise ValueError("Phase shift failed spatial verification")
    return H,{"model":"translation","method":"phase-correlation","phase_response":float(response),
              "spatial_correlation":score,"verified_regions":good}


def refine_ecc(a,b,H,info):
    """Subpixel global residual refinement, accepted only with independent gain."""
    if not hasattr(cv,"findTransformECC"):return H,{**info,"ecc_refinement":"unavailable"}
    old,n,good=agreement(a,b,H)
    if n<6 or old<.25:return H,info
    h,w=b.shape
    # ECC estimates a target-to-warped sampling transform. Compose its inverse
    # into H so original pixels are resampled only once.
    aligned=cv.warpPerspective(a,H,(w,h))
    valid=cv.warpPerspective(np.ones(a.shape,np.uint8),H,(w,h),flags=cv.INTER_NEAREST)
    valid=cv.erode(valid,np.ones((9,9),np.uint8))
    try:
        _,delta=cv.findTransformECC(b,aligned,np.eye(2,3,dtype=np.float32),cv.MOTION_AFFINE,
                   (cv.TERM_CRITERIA_COUNT|cv.TERM_CRITERIA_EPS,40,1e-5),valid,5)
        residual=np.vstack([delta,[0,0,1]])
        corners=np.float32([[[0,0],[w,0],[w,h],[0,h]]])
        shift=cv.perspectiveTransform(corners,residual)-corners
        if np.max(np.linalg.norm(shift,axis=2))>3.:return H,info
        candidate=np.linalg.inv(residual)@H
        if not geometry_ok(candidate,a,b):return H,info
        new,nn,gg=agreement(a,b,candidate)
        if nn>=n-1 and gg>=good and new>old+.005:
            return candidate,{**info,"ecc_refinement":"accepted","correlation_before":old,"correlation_after":new}
    except (cv.error,np.linalg.LinAlgError):pass
    return H,{**info,"ecc_refinement":"not-beneficial","spatial_correlation":old}


def estimate(source,target):
    """Try feature models, alternative descriptors and verified phase fallback."""
    a,sa=proxy(source);b,sb=proxy(target)
    attempts=[]
    result=None
    for detector in ("sift","akaze"):
        try:
            H,info=feature_estimate(a,b,detector)
            result=(H,info);break
        except (ValueError,cv.error,np.linalg.LinAlgError) as exc:
            attempts.append({"method":detector,"reason":str(exc)})
    if result is None:
        H,info=phase_estimate(a,b)
    else:H,info=result
    H,info=refine_ecc(a,b,H,info)
    H=np.linalg.inv(sb)@H@sa
    return H/H[2,2],{**info,"fallback_attempts":attempts}


def warp(source,target,H):
    h,w=target.shape[:2]
    warped=cv.warpPerspective(source,H,(w,h),flags=cv.INTER_LINEAR)
    mask=cv.warpPerspective(np.full(source.shape[:2],255,np.uint8),H,(w,h),flags=cv.INTER_NEAREST)
    mask=cv.erode(mask,np.ones((3,3),np.uint8),borderType=cv.BORDER_CONSTANT,borderValue=0)>0
    if mask.mean()<.65:raise ValueError("Insufficient common valid area for stack")
    return warped,mask


def align(source,target):
    H,info=estimate(source,target)
    warped,mask=warp(source,target,H)
    return H,warped,mask,{**info,"valid_fraction":float(mask.mean())}


def plan(images):
    """Try the preferred reference first; retry up to two alternative anchors."""
    if not images:raise ValueError("Empty exposure group")
    first=choose_reference(images)
    ranked=sorted((i for i in range(len(images)) if i!=first),key=lambda i:score(images[i])[0],reverse=True)
    best=None;attempted=[];cache={}
    for attempt,ref in enumerate([first,*ranked[:2]]):
        progress.update('Try alignment reference',detail=f'Reference {ref+1}, attempt {attempt+1}')
        accepted={ref:(np.eye(3),{"model":"reference","valid_fraction":1.})}
        rejected=[]
        for i in range(len(images)):
            if i==ref:continue
            progress.update(f'Match reference {ref+1} to frames',i,len(images),f'Source {i+1}',fraction=(attempt+i/len(images))/max(1,len([first,*ranked[:2]])))
            try:
                key=(i,ref)
                if key not in cache:cache[key]=estimate(images[i],images[ref])
                accepted[i]=cache[key]
            except (ValueError,cv.error,np.linalg.LinAlgError) as exc:
                rejected.append({"index":i,"reason":str(exc)})
        # One verified intermediary can rescue a weak direct exposure match.
        unresolved=[]
        for row in rejected:
            i=row["index"];rescued=False
            for j in list(accepted)[:4]:
                if j==ref:continue
                try:
                    key=(i,j)
                    if key not in cache:cache[key]=estimate(images[i],images[j])
                    H=accepted[j][0]@cache[key][0]
                    a,sa=proxy(images[i]);b,sb=proxy(images[ref])
                    P=sb@H@np.linalg.inv(sa)
                    if not geometry_ok(P,a,b):continue
                    corr,n,good=agreement(a,b,P)
                    if n<6 or good<max(5,int(np.ceil(n*.7))) or corr<.5:continue
                    accepted[i]=(H/H[2,2],{"model":"homography","method":"verified-intermediary",
                                   "via":j,"spatial_correlation":corr,"verified_regions":good})
                    rescued=True;break
                except (ValueError,cv.error,np.linalg.LinAlgError):continue
            if not rescued:unresolved.append(row)
        attempted.append({"reference":ref,"accepted":len(accepted),"rejected":len(unresolved)})
        if best is None or len(accepted)>len(best[1]):best=(ref,accepted,unresolved)
        if not unresolved:break
    ref,accepted,rejected=best
    for H,info in accepted.values():info["reference_attempts"]=attempted
    return ref,accepted,rejected


def register(images,local_refine=False):
    if not images:
        raise ValueError("Empty exposure group")
    ref,transforms,rejected=plan(images)
    target=images[ref]
    aligned=[]
    for i,(H,info) in sorted(transforms.items()):
        im=images[i]
        try:
            if i==ref:
                warped,mask=target,np.ones(target.shape[:2],bool)
                info={"model":"reference","valid_fraction":1.}
            else:
                warped,mask=warp(im,target,H)
                info={**info,"valid_fraction":float(mask.mean())}
                if local_refine:
                    import meshwarp
                    try:
                        warped,mask,details=meshwarp.best(warped,target,mask)
                        info.update(details)
                    except (ValueError,cv.error,MemoryError) as exc:
                        info.update(local_refinement='global-fallback',local_reason=str(exc))
            aligned.append((i,warped,mask,info))
        except (ValueError,cv.error,np.linalg.LinAlgError) as exc:
            rejected.append({"index":i,"reason":str(exc)})
    return ref,aligned,rejected
