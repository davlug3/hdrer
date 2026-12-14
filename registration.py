"""Exposure-robust global handheld registration. Local warps are future work."""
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
    raw = cv.cvtColor(im,cv.COLOR_BGR2GRAY)
    valid = float(np.mean((raw>12)&(raw<243)))
    sharp = float(cv.Laplacian(gray,cv.CV_32F).var())
    return np.log1p(sharp)*valid, {"sharpness":sharp,"usable_fraction":valid}


def choose_reference(images):
    return max(range(len(images)),key=lambda i:score(images[i])[0])


def align(source, target):
    """Return source-to-target homography, full-resolution image and valid mask."""
    a,sa=proxy(source)
    b,sb=proxy(target)
    sift=cv.SIFT_create(nfeatures=4000)
    ka,da=sift.detectAndCompute(a,None)
    kb,db=sift.detectAndCompute(b,None)
    if da is None or db is None or min(len(da),len(db))<2:
        raise ValueError("Insufficient features for registration")
    matcher=cv.BFMatcher(cv.NORM_L2)
    def good(x,y):
        return {p[0].queryIdx:p[0].trainIdx for p in matcher.knnMatch(x,y,k=2)
                if len(p)==2 and p[0].distance<.78*p[1].distance}
    ab,ba=good(da,db),good(db,da)
    pairs=[(i,j) for i,j in ab.items() if ba.get(j)==i]
    if len(pairs)<16:
        raise ValueError("Insufficient mutual feature matches")
    src=np.float32([ka[i].pt for i,j in pairs])
    dst=np.float32([kb[j].pt for i,j in pairs])
    candidates=[]
    affine,mask=cv.estimateAffinePartial2D(src,dst,method=cv.RANSAC,ransacReprojThreshold=2.)
    if affine is not None:
        candidates.append(("similarity",np.vstack([affine,[0,0,1]]),mask))
    H,mask=cv.findHomography(src,dst,cv.RANSAC,2.)
    if H is not None:
        candidates.append(("homography",H,mask))
    valid=[]
    for name,H,mask in candidates:
        if mask is None or not np.isfinite(H).all():
            continue
        keep=mask.ravel().astype(bool)
        if keep.sum()<14 or keep.mean()<.5:
            continue
        coverage=min(cv.contourArea(cv.convexHull(src[keep]))/a.size,
                     cv.contourArea(cv.convexHull(dst[keep]))/b.size)
        if coverage<.06:
            continue
        corners=np.float32([[0,0],[a.shape[1],0],[a.shape[1],a.shape[0]],[0,a.shape[0]]])
        denominator=corners@H[2,:2]+H[2,2]
        if not (np.all(denominator>1e-8) or np.all(denominator< -1e-8)):
            continue
        projected=cv.perspectiveTransform(corners[None],H)[0]
        if not np.isfinite(projected).all() or not cv.isContourConvex(projected):
            continue
        area=cv.contourArea(projected)/b.size
        if not .65<=area<=1.5:
            continue
        pred=cv.perspectiveTransform(src[None],H)[0]
        err=np.linalg.norm(pred-dst,axis=1)
        # Evaluate on all mutual matches, not only each model's chosen inliers.
        cost=float(np.mean(np.minimum(err,8.))) + (.15 if name=="homography" else 0.)
        valid.append((cost,name,H,keep,err,coverage))
    if not valid:
        raise ValueError("No geometrically reliable handheld transform")
    _,name,H,keep,err,coverage=min(valid,key=lambda x:x[0])
    # Feature coordinates are subpixel; refine later with masked photometric ECC.
    H=np.linalg.inv(sb)@H@sa
    h,w=target.shape[:2]
    warped=cv.warpPerspective(source,H,(w,h),flags=cv.INTER_LINEAR)
    mask=cv.warpPerspective(np.full(source.shape[:2],255,np.uint8),H,(w,h),
                            flags=cv.INTER_NEAREST)
    # Exclude bilinear interpolation across the source edge.
    mask=cv.erode(mask,np.ones((3,3),np.uint8),borderType=cv.BORDER_CONSTANT,borderValue=0)>0
    if mask.mean()<.65:
        raise ValueError("Insufficient common valid area for bracket")
    return H,warped,mask,{"model":name,"inliers":int(keep.sum()),
                          "median_error_proxy_px":float(np.median(err[keep])),
                          "feature_coverage":float(coverage),"valid_fraction":float(mask.mean())}


def register(images,local_refine=False):
    if not images:
        raise ValueError("Empty exposure group")
    ref=choose_reference(images)
    target=images[ref]
    aligned=[]
    rejected=[]
    for i,im in enumerate(images):
        try:
            if i==ref:
                warped,mask=target,np.ones(target.shape[:2],bool)
                info={"model":"reference","valid_fraction":1.}
            else:
                _,warped,mask,info=align(im,target)
                if local_refine:
                    import localwarp
                    try:
                        warped,mask,details=localwarp.refine(warped,target,mask)
                        info.update(details)
                    except (ValueError,cv.error,MemoryError) as exc:
                        info.update(local_refinement='global-fallback',local_reason=str(exc))
            aligned.append((i,warped,mask,info))
        except (ValueError,cv.error,np.linalg.LinAlgError) as exc:
            rejected.append({"index":i,"reason":str(exc)})
    return ref,aligned,rejected
