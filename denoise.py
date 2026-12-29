"""Repeated-exposure stack denoising, not HDR or generative detail recovery."""
import argparse
import json
from pathlib import Path
import sys
import tempfile

import progress
import cv2 as cv
import numpy as np

import analyze
import hdrer
import registration
import review
import stitch_auto


def merge(aligned,reference,strip=96,linear_input=False,linear_output=False,store=None):
    """Robust temporal average; keep reference in inconsistent moving regions.

    Uses local smoothed differences to distinguish coherent scene changes from
    random noise. Thresholds are heuristic; no calibrated sensor noise model.
    """
    target=next(im for i,im,mask,info in aligned if i==reference)
    h,w=target.shape[:2]
    dtype=np.float32 if linear_output else np.uint16
    if store:
        import frame_store
        strip=frame_store.strip_rows(w,100,store.budget,strip)
    out=store.array((h,w,3),dtype) if store else np.empty((h,w,3),dtype)
    def signal(im):
        return im.astype(np.float32)/(65535 if linear_input else 255)
    def linear(im):
        return signal(im) if linear_input else stitch_auto.linearize(im)
    def compare(im):
        # Perceptual comparison improves sensitivity to motion in RAW shadows.
        x=signal(im)
        return np.sqrt(x) if linear_input else x
    counts=0; possible=0
    # Estimate noise from high-pass residuals of aligned frame pairs on proxies.
    thresholds={}
    step=max(4,int(np.ceil(max(h,w)/800)))
    for i,im,mask,info in aligned:
        if i==reference:continue
        a=compare(im[::step,::step])
        b=compare(target[::step,::step])
        diff=a-b
        hp=diff-cv.GaussianBlur(diff,(5,5),1)
        values=hp[mask[::step,::step]]
        sigma=float(np.median(np.abs(values-np.median(values))))*1.4826 if values.size else .03
        thresholds[i]=float(np.clip(3*sigma,.025,.14))
    for y in range(0,h,strip):
        progress.update('Merge noise-reduction strips',y,h,'Image rows')
        end=min(y+strip,h)
        start=max(0,y-8);stop=min(h,end+8)
        ref=compare(target[start:stop])
        total=linear(target[start:stop])
        weight=np.ones(ref.shape[:2],np.float32)
        for i,im,mask,info in aligned:
            if i==reference:continue
            current=compare(im[start:stop])
            delta=current-ref
            smooth=cv.GaussianBlur(delta,(9,9),2)
            error=np.max(np.abs(smooth),axis=2)
            # Reject coherent differences, including foreground movement.
            bad=(error>thresholds[i])|(~mask[start:stop])
            bad=cv.dilate(bad.astype(np.uint8),np.ones((5,5),np.uint8))>0
            # Strong isolated disagreements (hot pixels, occlusions) get low weight.
            residual=np.max(np.abs(delta),axis=2)
            accept=~bad
            wt=np.where(accept,np.minimum(1.,(thresholds[i]*3/np.maximum(residual,1e-6))**2),0).astype(np.float32)
            total+=linear(im[start:stop])*wt[...,None]
            weight+=wt
        core=slice(y-start,end-start)
        merged=(total/weight[...,None])[core]
        out[y:end]=merged if linear_output else stitch_auto.encode(merged)
        counts+=float(weight[core].sum())
        possible+=(end-y)*w
    return out,{"mean_effective_weighted_frames":counts/possible,
                "aligned_frames":len(aligned),"motion_policy":"reference-preserving weighted average",
                "noise_thresholds":thresholds}


def run(folder,output,report_path,preview,max_mp=24,quality="best",partial=False,review_path=None):
    paths=[Path(output),Path(report_path),Path(preview)]
    if len({p.resolve() for p in paths})!=3 or any(p.exists() for p in paths):
        raise ValueError("Use distinct new output paths")
    if paths[0].suffix.lower()!=".png" or paths[2].suffix.lower()!=".png":
        raise ValueError("Noise reduction exports SDR PNG")
    report={"status":"rendering","workflow":"denoise","radiance_model":"display-referred SDR"}
    try:
        inventory=analyze.analyze(folder)
        if review_path:inventory=review.load(inventory,review_path)
        report.update(source_images=inventory["images"],duplicates=inventory["duplicates"],rejected=inventory["rejected"])
        if len(inventory["groups"])!=1 or len(inventory["images"])<2:
            raise ValueError("Noise reduction requires repeated photos of one angle; review the groups")
        if inventory["rejected"] and not partial:raise ValueError("Unreadable inputs; inspect report")
        levels=[r["exposure"].get("log2_relative_signal_proxy") for r in inventory["metadata"]]
        known=[x for x in levels if x is not None]
        if len(known)>=2 and max(known)-min(known)>.35:
            raise ValueError("Exposure differences detected; use HDR Merge instead")
        ims=[hdrer.read_image(p) for p in inventory["images"]]
        if sum(im.shape[0]*im.shape[1] for im in ims)>max_mp*2e6:
            raise ValueError("Stack exceeds configured working-set limit")
        print("Align repeated exposures",flush=True)
        ref,aligned,rejected=registration.register(ims,local_refine=quality=="best")
        report["registration_rejected"]=rejected
        if len(aligned)<2 or (rejected and not partial):raise ValueError("Too few reliably aligned frames or rejected inputs")
        # Reject global brightness changes even when exposure metadata is unavailable.
        target=ims[ref]
        # Match the bounded proxy sampling used by merge() when checking
        # whether repeated frames have compatible global brightness.
        step=max(4,int(np.ceil(max(target.shape[:2])/800)))
        compatible=[]
        for i,im,mask,info in aligned:
            if i==ref:compatible.append((i,im,mask,info));continue
            valid=mask[::step,::step].copy()
            a=im[::step,::step].astype(np.float32)
            b=target[::step,::step].astype(np.float32)
            valid &= (a.min(axis=2)>15)&(a.max(axis=2)<240)&(b.min(axis=2)>15)&(b.max(axis=2)<240)
            if valid.sum()<32 or abs(float(np.median((a-b)[valid])))>8:
                report.setdefault("photometric_rejected",[]).append(i)
                continue
            compatible.append((i,im,mask,info))
        if len(compatible)<2 or (len(compatible)!=len(aligned) and not partial):
            raise ValueError("Frames differ in brightness or lack comparable pixels; use HDR Merge or allow partial")
        print("Merge consistent detail and suppress random noise",flush=True)
        result,stats=merge(compatible,ref)
        if not cv.imwrite(str(paths[0]),result):raise ValueError("Cannot encode result")
        h,w=result.shape[:2];scale=min(1.,1600/max(h,w))
        small=cv.resize(result,(max(1,round(w*scale)),max(1,round(h*scale))),interpolation=cv.INTER_AREA) if scale<1 else result
        if not cv.imwrite(str(paths[2]),small):raise ValueError("Cannot encode preview")
        report.update(status="completed",dimensions=[w,h],reference=ref,**stats)
    except Exception as exc:
        report.update(status="failed",error=str(exc));raise
    finally:paths[1].write_text(json.dumps(report,allow_nan=False,indent=2))
    return report


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("folder");p.add_argument("-o","--output",required=True);p.add_argument("--report",required=True);p.add_argument("--preview",required=True)
    p.add_argument("--max-mp",type=int,default=24);p.add_argument("--quality",choices=["best","fast"],default="best")
    p.add_argument("--allow-partial",action="store_true");p.add_argument("--review")
    a=p.parse_args();cv.setNumThreads(2)
    if not 1<=a.max_mp<=200:p.error("Invalid pixel limit")
    try:run(a.folder,a.output,a.report,a.preview,a.max_mp,a.quality,a.allow_partial,a.review)
    except (ValueError,OSError,cv.error,MemoryError,np.linalg.LinAlgError) as exc:print(str(exc),file=sys.stderr);return 1
    return 0


if __name__=="__main__":sys.exit(main())
