"""Non-generative stack strategies on already registered, masked frames.

Consensus cannot identify a person or guarantee that a persistent foreground is
background. Only actual aligned observations contribute to the result.
"""
import progress
import cv2 as cv
import numpy as np

import denoise
import stitch_auto

PURPOSES=("auto","noise_reduce","remove_people","clean_plate")


def merge(aligned,reference,purpose="noise_reduce",linear_input=False,strip=48,store=None):
    if purpose not in PURPOSES:
        raise ValueError("Unknown stack purpose")
    if not aligned:
        raise ValueError("Empty registered stack")
    if purpose=="noise_reduce":
        out,stats=denoise.merge(aligned,reference,linear_input=linear_input,linear_output=True,store=store)
        return out,{**stats,"strategy":"noise_reduce"}
    target=next(im for i,im,mask,info in aligned if i==reference)
    h,w=target.shape[:2]
    if any(im.shape!=target.shape or mask.shape!=(h,w) for i,im,mask,info in aligned):
        raise ValueError("Incompatible registered stack")
    if not next(mask for i,im,mask,info in aligned if i==reference).all():
        raise ValueError("Reference must cover the output")
    def linear(im):
        return im.astype(np.float32)/65535 if linear_input else stitch_auto.linearize(im)
    def compare(im):
        return np.sqrt(im.astype(np.float32)/65535) if linear_input else im.astype(np.float32)/255
    # Robust noise estimate; conservative ceiling prevents large foreground
    # differences from becoming the acceptance tolerance.
    step=max(4,int(np.ceil(max(h,w)/800)))
    ref_sample=compare(target[::step,::step])
    estimates=[]
    for i,im,mask,info in aligned:
        if i==reference:continue
        diff=compare(im[::step,::step])-ref_sample
        hp=diff-cv.GaussianBlur(diff,(5,5),1)
        values=hp[mask[::step,::step]]
        if values.size:
            estimates.append(float(np.median(np.abs(values-np.median(values))))*1.4826)
    tolerance=float(np.clip(3*np.median(estimates) if estimates else .03,.025,.09))
    out=store.array((h,w,3),np.float32) if store else np.empty((h,w,3),np.float32)
    consensus_pixels=replaced_pixels=uncertain_pixels=0
    # Tile both dimensions to keep the temporal median memory bounded by the
    # number of frames, not image dimensions. Halo covers spatial comparisons.
    if store:
        strip=max(1,min(strip,store.budget//max(1,len(aligned)*512*128)))
    tile_w=max(1,min(512,1_000_000//max(1,len(aligned)*(strip+8))))
    for y in range(0,h,strip):
        progress.update('Merge temporal consensus tiles',y,h,'Image rows')
        for x in range(0,w,tile_w):
            ye,xe=min(y+strip,h),min(x+tile_w,w)
            top,left=max(0,y-4),max(0,x-4)
            bottom,right=min(h,ye+4),min(w,xe+4)
            sl=(slice(top,bottom),slice(left,right))
            core=(slice(y-top,ye-top),slice(x-left,xe-left))
            values=np.stack([compare(im[sl]) for i,im,mask,info in aligned])
            valid=np.stack([mask[sl] for i,im,mask,info in aligned])
            # Median is a proposal only; never output synthetic channel medians.
            values[~valid]=np.nan
            proposal=np.nanmedian(values,axis=0)
            count=valid.sum(axis=0)
            support=np.zeros(count.shape,np.int32)
            num=np.zeros((*count.shape,3),np.float32)
            ref_agrees=np.zeros(count.shape,bool)
            for k,(i,im,mask,info) in enumerate(aligned):
                residual=np.max(np.abs(np.nan_to_num(values[k]-proposal,nan=0)),axis=2)
                local=cv.GaussianBlur(residual*valid[k],(5,5),1)
                denom=cv.GaussianBlur(valid[k].astype(np.float32),(5,5),1)
                local/=np.maximum(denom,1e-6)
                accept=valid[k]&(residual<=2*tolerance)&(local<=tolerance)
                support+=accept
                num+=linear(im[sl])*accept[...,None]
                if i==reference:ref_agrees=accept
            # A majority is essential for temporal background consensus.
            # Clean plate additionally requires >= 2/3 agreeing observations.
            reliable=(count>=3)&(support>=2)&(2*support>count)
            if purpose=="clean_plate":reliable &= 3*support>=2*count
            merged=np.divide(num,support[...,None],out=linear(target[sl]),where=support[...,None]>0)
            reference_color=linear(target[sl])
            merged=np.where(reliable[...,None],merged,reference_color)
            out[y:ye,x:xe]=merged[core]
            consensus_pixels+=int(reliable[core].sum())
            replaced_pixels+=int((reliable&~ref_agrees)[core].sum())
            uncertain_pixels+=int((~reliable)[core].sum())
    n=h*w
    return out,{"strategy":"temporal_consensus" if purpose=="auto" else purpose,
                "aligned_frames":len(aligned),"consensus_fraction":consensus_pixels/n,
                "reference_outlier_replaced_fraction":replaced_pixels/n,
                "uncertain_reference_fallback_fraction":uncertain_pixels/n,
                "consensus_tolerance":tolerance,
                "motion_policy":"observed majority consensus, reference fallback",
                "warning":"Consensus is not semantic people detection; persistent occlusions can remain."}
