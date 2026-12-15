"""Experimental native LibRaw automatic pipeline; fixed-camera shutter brackets."""
import argparse
import json
import math
from pathlib import Path
import subprocess
import sys
import tempfile

import progress
import performance
import live_preview
import cv2 as cv
import numpy as np

import analyze
import auto
import hdrer
import metadata
import projection
import registration
import frame_store
import seams
import tiles

EXT={".dng",".cr2",".cr3",".nef",".arw",".raf",".orf",".rw2",".pef"}


def decode(path,decoder,workspace):
    dest=Path(workspace)/"decode.ppm"
    try:
        proc=subprocess.run([str(Path(decoder).resolve()),str(path),str(dest)],
                            capture_output=True,text=True,timeout=180)
        if proc.returncode:
            raise ValueError(f"LibRaw failed for {path}: {proc.stderr.strip()}")
        im=cv.imread(str(dest),cv.IMREAD_UNCHANGED)
        if im is None or im.dtype!=np.uint16 or im.ndim!=3 or im.shape[2]!=3:
            raise ValueError("Decoder did not produce 16-bit RGB")
        return im
    finally:
        dest.unlink(missing_ok=True)


def proxy(im):
    out=np.empty(im.shape,np.uint8)
    rows=frame_store.strip_rows(im.shape[1],64)
    for y in range(0,im.shape[0],rows):
        x=im[y:y+rows].astype(np.float32)/65535
        s=np.where(x<=.0031308,12.92*x,1.055*np.power(x,1/2.4)-.055)
        out[y:y+rows]=np.round(np.clip(s,0,1)*255).astype(np.uint8)
    return out


def merge_linear(aligned,times,ref,ghost_stops=.75,store=None):
    """Linear radiance from developed uint16 data, with conservative motion fallback."""
    if not aligned:
        raise ValueError("Empty RAW bracket")
    h,w=aligned[0][1].shape[:2]
    out=store.array((h,w,3),np.float32) if store else np.zeros((h,w,3),np.float32)
    mask=store.array((h,w),np.bool_) if store else np.zeros((h,w),bool)
    mask[:]=False
    import frame_store
    rows=frame_store.strip_rows(w,128,store.budget if store else None)
    moving=0
    ordered=sorted(aligned,key=lambda x:x[0]!=ref)
    for y in range(0,h,rows):
        sl=slice(y,min(h,y+rows))
        progress.update('Reconstruct linear radiance',y,h,'Image rows')
        shape=out[sl].shape
        num=np.zeros(shape,np.float32)
        den=np.zeros(shape,np.float32)
        anchor=np.zeros(shape,np.float32)
        quality=np.full(shape[:2],-1.,np.float32)
        anchor_usable=np.zeros(shape[:2],bool)
        for i,im,valid in ordered:
            x=im[sl].astype(np.float32)/65535
            v=valid[sl]
            radiance=x/times[i]
            well=np.min(np.minimum(x,1-x),axis=2)
            usable=v&(well>.015)
            score=well+((1. if i==ref else 0.)*usable)
            select=v&(score>quality)
            anchor[select]=radiance[select]
            quality[select]=score[select]
            anchor_usable[select]=usable[select]
            mask[sl]|=v
        motion=np.zeros(shape[:2],bool)
        for i,im,valid in ordered:
            x=im[sl].astype(np.float32)/65535
            r=x/times[i]
            weight=np.minimum(x,1-x)*valid[sl,...,None]
            usable=(weight.min(axis=2)>.015)&anchor_usable
            err=np.max(np.abs(np.log2(np.maximum(r,1e-8)/np.maximum(anchor,1e-8))),axis=2)
            motion|=usable&(err>ghost_stops)
            num+=r*weight
            den+=weight
        merged=np.divide(num,den,out=anchor.copy(),where=den>1e-8)
        merged[motion]=anchor[motion]
        merged[~mask[sl]]=0
        out[sl]=merged
        moving+=int(motion.sum())
    return out,mask,{"motion_fraction":moving/(h*w),"exposure_count":len(aligned)}


def run(folder,output,decoder,max_mp=24,mode="spherical",allow_partial=False,preview=None,workflow=None,crop=False):
    output=Path(output).resolve()
    report_path=Path(str(output)+".json")
    if preview and (Path(preview).exists() or Path(preview).suffix.lower()!=".png"):
        raise ValueError("Use a new PNG preview path")
    if output.exists() or report_path.exists() or output.suffix.lower() not in {".hdr",".exr"}:
        raise ValueError("Use a new .hdr or .exr output")
    source=sorted(p.resolve() for p in Path(folder).iterdir() if p.is_file() and p.suffix.lower() in EXT)
    if not source:
        raise ValueError("No supported RAW files found")
    records,warnings=metadata.inventory(source)
    records=[r for r in records if not r.get("duplicate_of")]
    if any(r.get("error") for r in records):
        raise ValueError("Unable to inventory RAW inputs")
    times=auto.exposure_schedule(records)
    report={"status":"rendering","source_records":records,"warnings":warnings,
            "radiance_model":"libraw-linear-developed-fixed-camera","groups":[]}
    try:
        with tempfile.TemporaryDirectory(prefix="hdrer-raw-",dir=output.parent) as tmp:
            root=Path(tmp); proxies=root/"proxies";proxies.mkdir()
            paths=[]
            # Store originals as disk-backed uint16 arrays; grouping uses native-size
            # geometry via reduced proxies produced inside analyze.
            progress.phase('Develop RAW images',0,.12)
            for i,r in enumerate(records):
                progress.update('Decode RAW frame',i,len(records),f'Frame {i+1} of {len(records)}')
                print(f"Decode RAW {i+1}/{len(records)}",file=sys.stderr)
                im=decode(r["path"],decoder,root)
                if frame_store.memory_budget()<im.nbytes:print("Large RAW frame decoded; subsequent processing uses disk-backed buffers",file=sys.stderr)
                path=root/f"linear-{i}.npy"
                frame_store.require_disk(root,im.nbytes*2)
                np.save(path,im);paths.append(path)
                p=proxy(im)
                if not cv.imwrite(str(proxies/f"{i:08}.png"),p):
                    raise ValueError("Cannot write grouping proxy")
                del im,p
            progress.phase('Group viewing angles',.12,.20)
            analysis=analyze.analyze(proxies)
            if not analysis["groups"]:
                raise ValueError("No RAW angle groups")
            if (analysis["rejected"] or analysis["ambiguous"]) and not allow_partial:
                raise ValueError("RAW grouping ambiguous; inspect inputs or allow partial")
            # Identical display proxies can correspond to different RAW inputs.
            # Do not silently drop their exposure information.
            if analysis["duplicates"]:
                raise ValueError("Identical RAW display proxies; separate source evidence required")
            groups=[[int(Path(analysis["images"][i]).stem) for i in g] for g in analysis["groups"]]
            if workflow=="hdr_merge" and (len(groups)!=1 or len(groups[0])<2):
                raise ValueError("HDR Merge requires one angle with multiple RAW exposures")
            if workflow=="hdr_stitch" and len(groups)<2:
                raise ValueError("HDR Stitching requires multiple angles; use HDR Merge")
            report["workflow"]=workflow or "raw_auto"
            files=[]; features=[]; camera_proxies=[]
            for k,g in enumerate(groups):
                progress.phase(f'Angle {k+1} of {len(groups)}',.20+.52*k/len(groups),.20+.52*(k+1)/len(groups),f'{len(g)} RAW frames')
                progress.segment('Load source frames',0,.15)
                scratch=tempfile.TemporaryDirectory(prefix="angle-",dir=root)
                store=frame_store.Store(scratch.name)
                ims=store.load([proxies/f"{i:08}.png" for i in g],hdrer.read_image)
                progress.segment('Match features and choose reference',.15,.35)
                ref_idx,transforms,failures=registration.plan(ims)
                ref=g[ref_idx]
                h,w=ims[ref_idx].shape[:2]
                aligned=[]; rejected=[{"index":g[row["index"]],"reason":row["reason"]} for row in failures]
                registration_info=[]
                progress.segment('Align RAW exposure frames',.35,.80)
                for idx,(local_idx,(H,details)) in enumerate(sorted(transforms.items())):
                    progress.step(f'Frame {idx+1} of {len(transforms)}',idx/len(transforms),(idx+1)/len(transforms))
                    i,im=g[local_idx],ims[local_idx]
                    live_preview.publish(im,f'Angle {k+1}/{len(groups)} · RAW source {idx+1}',reference=ims[ref_idx],detail='Reference (left) · developed RAW (right)')
                    linear=np.load(paths[i],mmap_mode="r")
                    try:
                        if i==ref:
                            aligned.append((i,linear,store.mask((h,w))))
                        else:
                            guidance,valid=store.warp(im,ims[ref_idx],H)
                            warped,valid=store.warp(linear,ims[ref_idx],H)
                            import meshwarp
                            try:
                                warped,valid,refinement=store.refine(guidance,ims[ref_idx],valid,payload=warped)
                                details={**details,**refinement}
                            except (ValueError,cv.error,MemoryError) as exc:
                                details={**details,"local_refinement":"global-fallback","local_reason":str(exc)}
                            aligned.append((i,warped,valid))
                        live_preview.publish(aligned[-1][1],f'Angle {k+1}/{len(groups)} · aligned RAW {idx+1}',reference=ims[ref_idx],mask=aligned[-1][2],linear=True,detail='Reference (left) · registered linear RAW (right)')
                        registration_info.append({"source":i,**details,"valid_fraction":float(aligned[-1][2].mean())})
                    except (ValueError,cv.error) as exc:
                        rejected.append({"index":i,"reason":str(exc)})
                if rejected and not allow_partial:
                    raise ValueError("RAW registration rejected a frame")
                progress.segment('Merge linear RAW radiance',.80,.96)
                merged,valid,info=merge_linear(aligned,times,ref,store=store)
                live_preview.publish(merged,f'Angle {k+1}/{len(groups)} · merged RAW HDR','Tone-mapped radiance',mask=valid,linear=True,force=True)
                progress.segment('Save merged angle',.96,1)
                file=root/f"view-{k}.npz"
                frame_store.require_disk(root,merged.nbytes+valid.nbytes)
                np.savez(file,hdr=merged,mask=valid);files.append(file)
                features.append(hdrer.proxy(ims[ref_idx]) if len(groups)>1 else
                                (None,None,None,(w,h)))
                gray,_=registration.proxy(ims[ref_idx],1200)
                camera_proxies.append(gray)
                report["groups"].append({"sources":g,"reference":ref,"rejected":rejected,"registration":registration_info,"resources":store.report(),**info})
                del ims,aligned,merged,valid
                scratch.cleanup()
            progress.phase('Solve panorama geometry',.72,.80,mode)
            if mode=="planar" or len(files)==1:
                transforms,loops=auto.geometry(features)
                if any(e["max_disagreement_px"]>max(8,features[e["b"]][3][0]*.02) for e in loops):
                    raise ValueError("Inconsistent planar geometry")
                report["geometry"]={"mode":"planar","loops":loops}
                progress.phase('Blend panorama',.80,.94)
                hdr,mask=tiles.compose(files,features,transforms,max_mp,root,tile=frame_store.tile_size())
            else:
                solution=projection.solve(camera_proxies,[f[3] for f in features],mode)
                progress.phase('Project and blend panorama',.80,.94)
                hdr,mask=projection.compose(files,solution,max_mp,root,seam_mode="graphcut",tile_size=frame_store.tile_size())
                report["geometry"]=solution[-1]
            live_preview.publish(hdr,'Panorama · reconstructed RAW HDR',mask=mask,linear=True,force=True)
            report["coverage_before_crop"]=float(mask.mean())
            if crop:
                import stitch_auto
                x0,y0,x1,y1=stitch_auto.crop_bounds(mask,True)
                report["crop"]=[x0,y0,x1,y1]
                report["crop_retained_fraction"]=(x1-x0)*(y1-y0)/mask.size
                hdr,mask=hdr[y0:y1,x0:x1],mask[y0:y1,x0:x1]
            progress.phase('Write HDR master',.94,.98,f'{hdr.shape[1]} × {hdr.shape[0]} pixels')
            hdrer.output(output,hdr,True)
            progress.phase('Generate preview and report',.98,.99)
            if preview and not cv.imwrite(str(preview),auto.tone_map(hdr,mask,frame_store.Store(root/'preview'))):
                raise ValueError("Cannot write RAW preview")
            report.update(status="completed",dimensions=[hdr.shape[1],hdr.shape[0]],
                          coverage_fraction=float(mask.mean()))
            report["warnings"].append("Developed RAW values may clip during color conversion; sensor-level calibration and real-camera validation pending.")
    except Exception as exc:
        report.update(status="failed",error=str(exc))
        raise
    finally:
        with report_path.open("x") as f:
            json.dump(report,f,indent=2,allow_nan=False)
    return report


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("folder")
    p.add_argument("-o","--output",required=True)
    p.add_argument("--decoder",default=str(Path(__file__).parent/"native/hdrer-raw-decode"))
    p.add_argument("--max-mp",type=float,default=24)
    p.add_argument("--projection",choices=["planar","spherical","cylindrical"],default="spherical")
    p.add_argument("--allow-partial",action="store_true")
    p.add_argument("--preview")
    p.add_argument("--crop",action="store_true")
    p.add_argument("--workflow",choices=["hdr_merge","hdr_stitch"])
    a=p.parse_args()
    if not math.isfinite(a.max_mp) or a.max_mp<=0:
        p.error("Positive finite pixel limit required")
    performance.configure(cv)
    try:
        run(a.folder,a.output,a.decoder,a.max_mp,a.projection,a.allow_partial,a.preview,a.workflow,a.crop)
        return 0
    except (ValueError,OSError,cv.error,MemoryError,subprocess.TimeoutExpired,np.linalg.LinAlgError) as exc:
        print(f"hdrer raw: {exc}",file=sys.stderr)
        return 1


if __name__=="__main__":
    sys.exit(main())
