"""Scene-relative radiance merge for compatible 8-bit camera exposures."""
import progress
import cv2 as cv
import numpy as np


def calibrate(aligned, times):
    if len(aligned)<2:
        raise ValueError("Calibration needs at least two aligned exposures")
    # Count common pixels in strips, then sample uniform ranks without a
    # full-resolution mask stack or full-resolution coordinate arrays.
    h,w=aligned[0][1].shape[:2]
    def common(y,end):
        m=np.ones((end-y,w),bool)
        for _,_,valid,_ in aligned:m &= valid[y:end]
        return m
    counts=[int(common(y,min(h,y+64)).sum()) for y in range(0,h,64)]
    total=sum(counts)
    if total<1024:
        raise ValueError("Insufficient common pixels for response calibration")
    rng=np.random.default_rng(42)
    ranks=np.sort(rng.choice(total,min(16384,total),replace=False))
    ys=[];xs=[];offset=0
    for y,n in zip(range(0,h,64),counts):
        selected=ranks[(ranks>=offset)&(ranks<offset+n)]-offset
        if len(selected):
            coords=np.flatnonzero(common(y,min(h,y+64)))[selected]
            ys.extend((coords//w+y).tolist());xs.extend((coords%w).tolist())
        offset+=n
    samples=[im[ys,xs].reshape(1,-1,3).copy() for _,im,_,_ in aligned]
    t=np.asarray([times[i] for i,_,_,_ in aligned],np.float32)
    crf=cv.createCalibrateDebevec(256,20.,True).process(samples,t)
    if crf.shape!=(256,1,3) or not np.isfinite(crf).all() or np.any(crf<=0):
        raise ValueError("Invalid calibrated response")
    # Grossly non-monotonic curves imply unsuitable samples or processing.
    if np.mean(np.diff(crf[:,0,:],axis=0)<0)>.15:
        raise ValueError("Unreliable non-monotonic camera response")
    return np.maximum.accumulate(crf,axis=0)


def _merge_strip(aligned,times,crf,reference,ghost_stops=0.4):
    """Coherent RGB weights and reference-first deghosting.

    Never synthesize a color from independent exposure choices per channel.
    A clipped or very dark channel makes the entire observation unreliable.
    """
    lut=crf[:,0,:]
    ordered=sorted(aligned,key=lambda x:x[0]!=reference)
    h,w=ordered[0][1].shape[:2]
    numerator=np.zeros((h,w,3),np.float32)
    denominator=np.zeros((h,w),np.float32)
    fallback=np.zeros_like(numerator)
    fallback_score=np.full((h,w),-1.,np.float32)
    anchor=np.zeros_like(numerator)
    anchor_score=np.zeros((h,w),np.float32)
    recoverable=np.zeros((h,w,3),bool)
    coherent=np.zeros((h,w),bool)
    def observation(i,im,mask):
        values=np.stack([lut[im[:,:,c],c] for c in range(3)],axis=-1)/times[i]
        # One scalar weight for the entire color, with a hard clipping guard.
        well=np.min(np.minimum(im,255-im),axis=2).astype(np.float32)
        good=mask&(np.min(im,axis=2)>=4)&(np.max(im,axis=2)<=250)
        return values,well,good
    for i,im,mask,_ in ordered:
        values,well,good=observation(i,im,mask)
        recoverable|=mask[...,None]&(im>=4)&(im<=250)
        coherent|=good
        quality=well+(128. if i==reference else 0.)*(well>12)
        take=good&(quality>anchor_score)
        anchor[take]=values[take];anchor_score[take]=quality[take]
        # If every exposure is clipped, keep the least clipped single source.
        # Do not claim that missing radiance or color was recovered.
        count=np.sum((im>=4)&(im<=250),axis=2)
        score=count.astype(np.float32)*128+well+(.01 if i==reference else 0.)
        take=mask&(score>fallback_score)
        fallback[take]=values[take];fallback_score[take]=score[take]
    motion=np.zeros((h,w),bool)
    for i,im,mask,_ in ordered:
        values,well,good=observation(i,im,mask)
        weight=(well/127.)**2*good
        # Compare exposure-normalized colors, but avoid declaring pure
        # quantization noise in deep shadows to be scene motion.
        usable=good&(well>12)&(anchor_score>12)
        delta=np.max(np.abs(np.log2(np.maximum(values,1e-12))-
                            np.log2(np.maximum(anchor,1e-12))),axis=2)
        motion|=usable&(delta>ghost_stops)
        numerator+=np.log(np.maximum(values,1e-12))*weight[...,None]
        denominator+=weight
    result=np.exp(numerator/np.maximum(denominator,1e-12)[...,None])
    result[~coherent]=fallback[~coherent]
    # Preserve one actual observation around disagreeing edges and moving
    # foliage. Dilation uses a matching halo in the strip scheduler.
    motion=cv.dilate(motion.astype(np.uint8),np.ones((7,7),np.uint8))>0
    use=motion&(anchor_score>0)
    result[use]=anchor[use]
    coverage=fallback_score>=0
    result[~coverage]=0
    if not np.isfinite(result).all():
        raise ValueError("Invalid merged radiance")
    return result.astype(np.float32),coverage,use,(~recoverable)&coverage[...,None],(~coherent)&coverage

def merge(aligned,times,crf,reference,ghost_stops=0.4,store=None,strip=None):
    """Full-resolution reconstruction in strips with motion dilation halos."""
    import frame_store
    h,w=aligned[0][1].shape[:2]
    import performance
    budget=store.budget if store else frame_store.memory_budget()
    # Independent strips include the same three-row motion halo. Split the
    # original working budget across the bounded number of in-flight strips.
    workers=performance.workers_for(budget,w*200*4*((strip or 16)+6)) if store else 1
    rows=strip or frame_store.strip_rows(w,200,max(1,budget//workers))
    out=store.array((h,w,3),np.float32) if store else np.empty((h,w,3),np.float32)
    mask=store.array((h,w),np.bool_) if store else np.empty((h,w),bool)
    moving=covered=unrecoverable=clipped=0
    def reconstruct(y):
        end=min(h,y+rows);top=max(0,y-3);bottom=min(h,end+3)
        sl=slice(top,bottom);core=slice(y-top,end-top)
        part=[(i,im[sl],valid[sl],info) for i,im,valid,info in aligned]
        result,coverage,motion,missing,clipped_color=_merge_strip(part,times,crf,reference,ghost_stops)
        return y,end,result[core],coverage[core],int(motion[core].sum()),int(coverage[core].sum()),int(missing[core].sum()),int(clipped_color[core].sum())
    progress.update("Schedule HDR strips",detail=f"{workers} workers; {rows} rows per strip")
    for y,end,result,coverage,m,c,u,v in performance.ordered_map(reconstruct,range(0,h,rows),workers):
        out[y:end]=result;mask[y:end]=coverage
        moving+=m;covered+=c;unrecoverable+=u;clipped+=v
        progress.update("Reconstruct HDR radiance",end,h,f"Image rows; {workers} workers")
    if store:out.flush();mask.flush()
    return out,mask,{"motion_fraction":moving/(h*w),
        "coverage_fraction":covered/(h*w),"exposure_count":len(aligned),
        "unrecoverable_channel_fraction":unrecoverable/(h*w*3),"no_unclipped_rgb_fraction":clipped/(h*w),
        "merge_policy":"coherent-rgb-reference-deghost","merge_strip_rows":rows,"merge_parallel_workers":workers}
