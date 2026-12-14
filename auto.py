#!/usr/bin/env python3
"""Conservative end-to-end planar HDR prototype, not a spherical renderer."""
import argparse
import json
import math
from pathlib import Path
import sys
import tempfile

import progress
import performance
import live_preview
import cv2 as cv
import numpy as np

import analyze
import hdrer
import registration
import radiance
import tiles
import seams
import multiband
import lens
import checkpoint
import frame_store
import projection as project


def exposure_schedule(records):
    """Only fixed camera/ISO/aperture; avoid pretending ISO gain is calibrated."""
    settings=[]
    times=[]
    for record in records:
        tags=record["tags"]
        e=record["exposure"]
        if not all(e[k] is not None for k in ("shutter_seconds","iso","f_number")):
            raise ValueError("Missing exposure metadata; automatic radiance reconstruction is unsafe")
        if not tags.get("Model") or not tags.get("Make"):
            raise ValueError("Camera identity missing")
        settings.append((tags.get("Make"),tags.get("Model"),tags.get("LensModel"),
                         tags.get("FocalLength"),e["iso"],e["f_number"],
                         tags.get("WhiteBalance"),tags.get("ColorSpace")))
        times.append(e["shutter_seconds"])
    if len(set(settings))!=1:
        raise ValueError("Mixed camera/lens/ISO/aperture/WB/color settings require photometric calibration")
    times=np.asarray(times,np.float32)
    if not np.isfinite(times).all() or np.any(times<=0):
        raise ValueError("Invalid exposure times")
    return times


def geometry(features):
    """Maximum-confidence connected planar tree, with loop discrepancy report."""
    n=len(features)
    if n==1:
        return [np.eye(3)],[]
    edges=[]
    for i in range(n):
        for j in range(i+1,n):
            try:
                H=hdrer.relative(features[i],features[j])
                # Reject transformations whose projected view exceeds plausible bounds.
                lo,hi=hdrer.bounds(H,features[j][3])
                w,h=features[i][3]
                if np.any(hi-lo>np.array([w,h])*4):
                    continue
                inv=np.linalg.inv(H)
                hdrer.bounds(inv,features[i][3])
                # Prefer overlap using transformed view bounds, not capture order.
                overlap=np.maximum(0,np.minimum(hi,[w,h])-np.maximum(lo,[0,0]))
                confidence=float(np.prod(overlap)/(w*h))
                if confidence<.08:
                    continue
                edges.append((confidence,i,j,H))
            except (ValueError,cv.error,np.linalg.LinAlgError,OverflowError):
                continue
    transforms={0:np.eye(3)}
    while len(transforms)<n:
        candidates=[e for e in edges if (e[1] in transforms)!=(e[2] in transforms)]
        if not candidates:
            raise ValueError("Disconnected panorama graph; insufficient verified overlap")
        _,i,j,H=max(candidates,key=lambda e:e[0])
        if i in transforms:
            T=transforms[i]@H
            dest=j
        else:
            T=transforms[j]@np.linalg.inv(H)
            dest=i
        if not np.isfinite(T).all() or abs(T[2,2])<1e-12:
            raise ValueError("Unstable global transform")
        transforms[dest]=T/T[2,2]
    loops=[]
    for _,i,j,H in edges:
        w,h=features[j][3]
        pts=np.float32([[[w/2,h/2],[w*.25,h*.25],[w*.75,h*.75]]])
        a=cv.perspectiveTransform(pts,transforms[i]@H)
        b=cv.perspectiveTransform(pts,transforms[j])
        err=float(np.max(np.linalg.norm(a-b,axis=2)))
        loops.append({"a":i,"b":j,"max_disagreement_px":err})
    return [transforms[i] for i in range(n)],loops


def compose(files,features,transforms,max_mp):
    boxes=[hdrer.bounds(H,f[3]) for H,f in zip(transforms,features)]
    lo=np.min([a for a,b in boxes],axis=0)
    hi=np.max([b for a,b in boxes],axis=0)
    w,h=map(int,hi-lo)
    if min(w,h)<=0 or max(w,h)>=32767 or w*h>max_mp*1_000_000:
        raise ValueError(f"Canvas {w}x{h} exceeds limits; no silent rescale")
    accum=np.zeros((h,w,3),np.float32)
    weights=np.zeros((h,w),np.float32)
    for path,H,(a,b) in zip(files,transforms,boxes):
        with np.load(path) as data:
            img,mask=data["hdr"],data["mask"]
        rw,rh=map(int,b-a)
        shift=np.array([[1.,0.,-float(a[0])],[0.,1.,-float(a[1])],[0.,0.,1.]])
        T=shift@H
        mask=mask.astype(np.float32)
        coverage=cv.warpPerspective(mask,T,(rw,rh))
        color=cv.warpPerspective(img*mask[...,None],T,(rw,rh))
        # Normalize interpolation against coverage, never blend black invalid pixels.
        color/=np.maximum(coverage,1e-8)[...,None]
        valid=(coverage>.99).astype(np.uint8)
        dist=cv.distanceTransform(np.pad(valid,1),cv.DIST_L2,3)[1:-1,1:-1]
        weight=np.minimum(dist/64.,1.)
        x,y=map(int,a-lo)
        accum[y:y+rh,x:x+rw]+=color*weight[...,None]
        weights[y:y+rh,x:x+rw]+=weight
    np.divide(accum,np.maximum(weights,1e-12)[...,None],out=accum)
    return accum,weights>0


def tone_map(hdr,mask,store=None):
    """Global luminance compression, sRGB encoding; no per-angle tone mapping."""
    if not np.any(mask):
        raise ValueError("No valid output coverage")
    coeff=np.array([.0722,.7152,.2126],np.float32)
    stride=max(1,int(np.sqrt(mask.size/250000)))
    sample_mask=mask[::stride,::stride]
    sample=(hdr[::stride,::stride]@coeff)[sample_mask]
    if not sample.size:
        sample=np.array([1.],np.float32)
    key=max(float(np.median(sample)),1e-8)
    result=store.array(hdr.shape,np.uint16) if store else np.empty(hdr.shape,np.uint16)
    rows=frame_store.strip_rows(hdr.shape[1],100,store.budget if store else None,256)
    for y in range(0,hdr.shape[0],rows):
        progress.update('Tone map preview',y,hdr.shape[0],'Image rows')
        sl=slice(y,min(y+rows,hdr.shape[0]))
        block=hdr[sl]
        luminance=block@coeff
        l=luminance/key
        compressed=l/(1+l)
        linear=block*(compressed/np.maximum(luminance,1e-8))[...,None]
        linear=np.clip(linear,0,1)
        srgb=np.where(linear<=.0031308,12.92*linear,1.055*linear**(1/2.4)-.055)
        result[sl]=np.round(np.clip(srgb,0,1)*65535).astype(np.uint16)
    return result


def run(folder,output,report_path,max_mp,preview=None,allow_partial=False,projection_mode="planar",level=False,
        seam_mode="feather",local_refine=False,tile_size=512,blend_mode="feather",bands=4,
        lens_profile=None,checkpoint_dir=None,review_path=None,workflow=None):
    if blend_mode not in ("feather","multiband") or not 1<=bands<=5 or tile_size<128 or tile_size%(2**bands):
        raise ValueError("Invalid blending or tile settings")
    paths=[Path(output),Path(report_path)]+([Path(preview)] if preview else [])
    if len({p.resolve() for p in paths})!=len(paths) or any(p.exists() for p in paths):
        raise ValueError("Output/report paths must be different and new")
    if Path(output).suffix.lower() not in (".hdr",".exr"):
        raise ValueError("Master must use .hdr or .exr")
    if preview and Path(preview).suffix.lower() not in (".png",".tif",".tiff"):
        raise ValueError("Preview requires 16-bit PNG or TIFF")
    progress.phase('Inspect source photos',0,.12)
    report=analyze.analyze(folder)
    if review_path:
        import review
        report=review.load(report,review_path)
    report["status"]="rendering"
    tile_size=min(tile_size,frame_store.tile_size())
    report["render_groups"]=[]
    report["resources"]={"output_limit_mp":max_mp,"memory_budget_mib":round(frame_store.memory_budget()/frame_store.MiB,1)}
    try:
        if workflow:
            from workflows import choose
            report["workflow"]=choose(workflow,"jpeg",report)
        if not report["groups"]:
            raise ValueError("No usable source images")
        if (report["ambiguous"] or report["rejected"]) and not allow_partial:
            raise ValueError("Ambiguous groups or unreadable inputs; inspect analysis or explicitly allow partial")
        all_times=exposure_schedule(report["metadata"])
        profile=lens.load(lens_profile,report["metadata"]) if lens_profile else None
        cache_key=checkpoint.fingerprint(report,{"local_refine":local_refine,"allow_partial":allow_partial,
                "lens_profile":Path(lens_profile).read_text() if lens_profile else None,
                "threads":cv.getNumThreads()}) if checkpoint_dir else None
        report["checkpoint"]={"enabled":bool(checkpoint_dir),"key":cache_key,"reused_angles":0}
        features=[]
        camera_proxies=[]
        with checkpoint.session(checkpoint_dir,cache_key) as cache, tempfile.TemporaryDirectory(prefix="hdrer-",dir=Path(output).resolve().parent) as tmp:
            # Calibrate once from the first usable multi-exposure angle.
            # Process one angle at a time and keep radiance on disk.
            ordered=sorted(report["groups"],key=lambda g:-len(set(all_times[g])))
            crf=None
            files=[]
            for group in ordered:
                angle=len(files);n=len(ordered)
                progress.phase(f'Angle {angle+1} of {n}',.12+.60*angle/n,.12+.60*(angle+1)/n,f'{len(group)} exposure frames')
                cached=checkpoint.load(cache,len(files),group)
                if cached is not None:
                    merged,mask,reference,cached_crf,entry=cached
                    if crf is not None and not np.array_equal(crf,cached_crf):
                        raise ValueError("Checkpoint camera response mismatch")
                    crf=cached_crf
                    entry["checkpoint_reused"]=True
                    report["checkpoint"]["reused_angles"]+=1
                    progress.update('Reuse completed checkpoint',1,1)
                    print(f"Reuse angle {len(files)+1}/{len(ordered)}",file=sys.stderr)
                    report["render_groups"].append(entry)
                else:
                    print(f"Registering angle {len(files)+1}/{len(ordered)}",file=sys.stderr)
                    scratch=tempfile.TemporaryDirectory(prefix="angle-",dir=tmp)
                    store=frame_store.Store(scratch.name)
                    progress.segment('Load source frames',0,.15,f'Working RAM target {store.budget//frame_store.MiB} MiB')
                    ims=store.load([report["images"][i] for i in group],hdrer.read_image)
                    times=all_times[group]
                    progress.segment('Choose reference and match features',.15,.35)
                    ref,transforms,rejected=registration.plan(ims)
                    aligned=[]
                    # Registration has already solved all source transforms.
                    # Keep only pending inputs, the reference, and accepted aligned buffers.
                    for i in range(len(ims)):
                        if i not in transforms and i!=ref:ims[i]=None
                    store.prune(ims)
                    progress.segment('Align exposure frames',.35,.75)
                    for k,(i,(H,info)) in enumerate(sorted(transforms.items())):
                        progress.step(f'Frame {k+1} of {len(transforms)}',k/len(transforms),(k+1)/len(transforms),f'Source {group[i]+1}')
                        live_preview.publish(ims[i],f'Angle {angle+1}/{n} · source frame {k+1}/{len(transforms)}',reference=ims[ref],detail='Reference (left) · input exposure (right)')
                        try:
                            if i==ref:
                                warped,valid=ims[i],store.mask(ims[ref].shape[:2])
                            else:
                                warped,valid=store.warp(ims[i],ims[ref],H)
                                if local_refine:
                                    progress.update('Refine local geometry',detail='Mesh and optical-flow verification')
                                    warped,valid,details=store.refine(warped,ims[ref],valid)
                                    info={**info,**details}
                            live_preview.publish(warped,f'Angle {angle+1}/{n} · aligned frame {k+1}/{len(transforms)}',reference=ims[ref],mask=valid,detail='Reference (left) · registered exposure (right)')
                            aligned.append((i,warped,valid,{**info,"valid_fraction":float(valid.mean())}))
                        except (ValueError,cv.error,np.linalg.LinAlgError) as exc:
                            rejected.append({"index":i,"reason":str(exc)})
                        finally:
                            if i!=ref:ims[i]=None
                            warped=valid=None
                            keep=[*ims,*(a for item in aligned for a in item[1:3])]
                            reclaimed=store.prune(keep)
                            del keep
                            if reclaimed:
                                progress.update('Release completed frame buffers',detail=f'{reclaimed/frame_store.MiB:.0f} MiB scratch files released')
                    if not aligned:raise ValueError("No usable aligned exposures")
                    entry={"sources":group,"reference":group[ref],"rejected":rejected,
                           "registration":[{"source":group[i],**info} for i,_,_,info in aligned]}
                    report["render_groups"].append(entry)
                    if rejected and not allow_partial:
                        raise ValueError("Bracket registration rejected source(s); inspect report or explicitly allow partial")
                    progress.segment('Calibrate camera response',.75,.80)
                    if crf is None:
                        distinct={}
                        for item in aligned:
                            distinct.setdefault(float(times[item[0]]),item)
                        if len(distinct)<2:
                            raise ValueError("No usable first bracket for shared response calibration")
                        crf=radiance.calibrate(list(distinct.values()),times)
                    progress.segment('Merge scene-linear HDR',.80,.96)
                    merged,mask,quality=radiance.merge(aligned,times,crf,ref,store=store)
                    entry['resources']=store.report()
                    entry.update(quality)
                    reference=ims[ref]
                    del ims,aligned
                    distinct=None;item=None
                    store.prune([merged,mask,reference])
                    if profile is not None:
                        merged,mask,reference,entry["lens"]=lens.correct(merged,mask,reference,profile)
                    checkpoint.save(cache,len(files),group,entry,merged,mask,reference,crf)
                live_preview.publish(merged,f'Angle {angle+1}/{n} · merged HDR','Tone-mapped scene-linear preview',mask=mask,linear=True,force=True)
                progress.segment('Save angle and extract panorama features',.96,1)
                features.append(hdrer.proxy(reference) if len(ordered)>1 else
                                (None,None,None,(reference.shape[1],reference.shape[0])))
                if projection_mode!="planar":
                    gray,_=registration.proxy(reference,1200)
                    camera_proxies.append(gray)
                # The checkpoint already contains the exact hdr/mask members
                # the compositors need. Avoid a second full-resolution copy.
                if cache is not None:
                    path=cache/f"angle-{len(files):06d}.npz"
                else:
                    path=Path(tmp)/f"{len(files)}.npz"
                    frame_store.require_disk(tmp,merged.nbytes+mask.nbytes)
                    np.savez(path,hdr=merged,mask=mask)
                files.append(path)
                del merged,mask,reference,cached
                if 'scratch' in locals():
                    scratch.cleanup();del scratch
            progress.phase('Solve panorama geometry',.72,.80,projection_mode)
            if projection_mode=="planar" or len(features)==1:
                transforms,loops=geometry(features)
                report["geometry"]={"mode":"planar-tree","loop_disagreement":loops}
                if any(e["max_disagreement_px"]>max(8,features[e["b"]][3][0]*.02) for e in loops):
                    raise ValueError("Inconsistent panorama loop geometry; global optimization required")
                progress.phase('Blend panorama',.80,.94)
                if seam_mode=="graphcut":
                    try:
                        files,report["seams"]=seams.optimize(files,features,transforms,tmp)
                    except (ValueError,cv.error,MemoryError) as exc:
                        report["seams"]={"mode":"feather-fallback","reason":str(exc)}
                if blend_mode=="multiband":
                    hdr,mask=multiband.compose(files,features,transforms,max_mp,tmp,tile=tile_size,levels=bands)
                else:
                    hdr,mask=tiles.compose(files,features,transforms,max_mp,tmp,tile=tile_size)
                report["rendering"]={"mode":"disk-backed-tiled-"+blend_mode,"tile_size":tile_size,"bands":bands if blend_mode=="multiband" else None}
            else:
                solution=project.solve(camera_proxies,[f[3] for f in features],projection_mode,level)
                report["geometry"]=solution[-1]
                progress.phase('Project and blend panorama',.80,.94)
                hdr,mask=project.compose(files,solution,max_mp,tmp,seam_mode=seam_mode,tile_size=tile_size,blend_mode=blend_mode,bands=bands)
                if 'seams' in solution[-1]:
                    report['seams']=solution[-1]['seams']
                report["rendering"]={"mode":"disk-backed-rotational-"+blend_mode,"tile_size":tile_size,"bands":bands if blend_mode=="multiband" else None}
            live_preview.publish(hdr,'Panorama · reconstructed HDR','Tone-mapped preview before master encoding',mask=mask,linear=True,force=True)
            report["coverage_fraction"]=float(mask.mean())
            report["dimensions"]=[hdr.shape[1],hdr.shape[0]]
            progress.phase('Write HDR master',.94,.98,f'{hdr.shape[1]} × {hdr.shape[0]} pixels')
            hdrer.output(output,hdr,True)
            progress.phase('Generate preview and report',.98,.99)
            if preview:
                if not cv.imwrite(str(preview),tone_map(hdr,mask,frame_store.Store(Path(tmp)/'preview'))):
                    raise ValueError("Preview encoding failed")
            report["status"]="completed"
            report["warnings"].append("Approximate encoded-camera calibration and heuristic motion detection; rotational mode has no 360 closure or parallax correction; not production quality.")
    except Exception as exc:
        report["status"]="failed"
        report["error"]=str(exc)
        raise
    finally:
        with Path(report_path).open("x") as f:
            json.dump(report,f,indent=2,allow_nan=False)
    return report


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("folder")
    p.add_argument("-o","--output",required=True)
    p.add_argument("--report",required=True)
    p.add_argument("--preview")
    p.add_argument("--max-mp",type=float,default=12)
    p.add_argument("--allow-partial",action="store_true")
    p.add_argument("--projection",choices=["planar","spherical","cylindrical"],default="planar")
    p.add_argument("--level",action="store_true",help="Optional horizontal wave correction in rotational mode")
    p.add_argument("--threads",type=int,default=None,help="Override automatic processing thread selection")
    p.add_argument("--seam",choices=["feather","graphcut"],default="feather")
    p.add_argument("--local-refine",action="store_true")
    p.add_argument("--tile",type=int,choices=[128,256,512,1024],default=512)
    p.add_argument("--blend",choices=["feather","multiband"],default="feather")
    p.add_argument("--bands",type=int,choices=range(1,6),default=4)
    p.add_argument("--lens-profile")
    p.add_argument("--checkpoint-dir")
    p.add_argument("--review")
    p.add_argument("--workflow",choices=["hdr_merge","hdr_stitch"])
    a=p.parse_args()
    if not math.isfinite(a.max_mp) or a.max_mp<=0 or (a.threads is not None and a.threads<1):
        p.error("Positive finite pixel budget and thread count required")
    performance.configure(cv,a.threads)
    try:
        run(a.folder,a.output,a.report,a.max_mp,a.preview,a.allow_partial,a.projection,a.level,a.seam,a.local_refine,a.tile,a.blend,a.bands,a.lens_profile,a.checkpoint_dir,a.review,a.workflow)
        return 0
    except (ValueError,OSError,cv.error,MemoryError,KeyError,TypeError,np.linalg.LinAlgError) as exc:
        print(f"hdrer auto: {exc}",file=sys.stderr)
        return 1


if __name__=="__main__":
    sys.exit(main())
