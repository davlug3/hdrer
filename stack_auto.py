"""Merge aligned repeated angle stacks, then optionally stitch the results."""
import argparse
import json
from pathlib import Path
import sys
import tempfile

import progress
import performance
import live_preview
import cv2 as cv
import numpy as np

import analyze
import auto
import stack_merge
import frame_store
import hdrer
import metadata
import raw_auto
import registration
import review
import stitch_auto


def check_exposures(records):
    known=[r["exposure"].get("log2_relative_signal_proxy") for r in records]
    known=[x for x in known if x is not None]
    if len(known)>=2 and max(known)-min(known)>.35:
        raise ValueError("Different exposures in one angle; use an HDR workflow")


def compatible(im,target,mask):
    step=max(4,int(np.ceil(max(target.shape[:2])/800)))
    a=im[::step,::step].astype(np.float32)/255
    b=target[::step,::step].astype(np.float32)/255
    valid=mask[::step,::step] & (a.min(axis=2)>.06)&(a.max(axis=2)<.94)&(b.min(axis=2)>.06)&(b.max(axis=2)<.94)
    return valid.sum()>=32 and np.max(np.abs(np.median((a-b)[valid],axis=0)))<=8/255


def raw_inventory(folder,root,decoder,max_mp,partial):
    source=sorted(p.resolve() for p in Path(folder).iterdir() if p.is_file() and p.suffix.lower() in raw_auto.EXT)
    if not source:raise ValueError("No RAW files found")
    records,warnings=metadata.inventory(source)
    if any(r.get("error") for r in records):raise ValueError("Cannot inventory RAW inputs")
    duplicates=[{"path":r["path"],"duplicate_of":r["duplicate_of"]} for r in records if r.get("duplicate_of")]
    records=[r for r in records if not r.get("duplicate_of")]
    auto.exposure_schedule(records) # Verify camera/lens/ISO/aperture and shutter metadata.
    proxy_dir=root/"raw-proxies";proxy_dir.mkdir()
    raw_paths=[]
    for i,r in enumerate(records):
        progress.update('Develop RAW source',i,len(records),f'Frame {i+1} of {len(records)}')
        print(f"Develop RAW {i+1}/{len(records)}",flush=True)
        im=raw_auto.decode(r["path"],decoder,root)
        if frame_store.memory_budget()<im.nbytes:print('Large RAW frame decoded; subsequent processing uses disk-backed buffers',flush=True)
        path=root/f"linear-{i}.npy"
        frame_store.require_disk(root,im.nbytes*2)
        np.save(path,im);raw_paths.append(path)
        if not cv.imwrite(str(proxy_dir/f"{i:08}.png"),raw_auto.proxy(im)):
            raise ValueError("Cannot write geometry proxy")
        del im
    inv=analyze.analyze(proxy_dir)
    if inv["duplicates"]:raise ValueError("Identical RAW proxies cannot be independently grouped")
    if (inv["ambiguous"] or inv["rejected"]) and not partial:
        raise ValueError("Ambiguous RAW groups or unreadable proxies")
    ids=[int(Path(p).stem) for p in inv["images"]]
    inv["duplicates"]=duplicates
    inv["metadata"]=[records[i] for i in ids]
    inv["original_images"]=[records[i]["path"] for i in ids]
    inv["warnings"]+=warnings
    return inv,[raw_paths[i] for i in ids]


def group_merge(inventory,group,raw_paths,quality,partial,max_mp,purpose='noise_reduce',store=None):
    if store is None:
        with tempfile.TemporaryDirectory(prefix='hdrer-stack-angle-') as tmp:
            return group_merge(inventory,group,raw_paths,quality,partial,max_mp,purpose,frame_store.Store(tmp))
    records=[inventory["metadata"][i] for i in group]
    check_exposures(records)
    progress.segment('Load source frames',0,.15)
    if raw_paths is not None:
        data=[np.load(raw_paths[i],mmap_mode="r") for i in group]
        # Geometry uses gamma-encoded proxies only; averaging remains linear.
        ims=store.load([inventory['images'][i] for i in group],hdrer.read_image)
    else:
        ims=store.load([inventory['images'][i] for i in group],hdrer.read_image)
        data=ims
    progress.segment('Choose reference and match features',.15,.35)
    ref,transforms,failures=registration.plan(ims)
    target=ims[ref]
    h,w=target.shape[:2]
    aligned=[];rejected=[{"source":group[row["index"]],"reason":row["reason"]} for row in failures]
    progress.segment('Align stack frames',.35,.80)
    for k,(i,(H,info)) in enumerate(sorted(transforms.items())):
        progress.step(f'Frame {k+1} of {len(transforms)}',k/len(transforms),(k+1)/len(transforms))
        im=ims[i]
        live_preview.publish(im,f'Stack · source frame {k+1}/{len(transforms)}',reference=target,detail='Reference (left) · input (right)')
        try:
            if i==ref:
                aligned.append((i,data[i],store.mask((h,w)),info));continue
            warped,mask=store.warp(im,target,H)
            info={**info,'valid_fraction':float(mask.mean())}
            if not compatible(warped,target,mask):
                raise ValueError("Exposure/color mismatch or insufficient comparable pixels")
            guidance=warped
            if raw_paths is not None:
                # Preserve linear uint16 values; never average 8-bit proxies.
                warped,mask=store.warp(data[i],target,H)
            if quality=="best" and purpose=="noise_reduce":
                import meshwarp
                try:
                    warped,mask,details=store.refine(guidance,target,mask,payload=warped)
                    info.update(details)
                except (ValueError,cv.error,MemoryError) as exc:info.update(local_refinement="global-fallback",local_reason=str(exc))
            elif purpose!="noise_reduce":
                # Foreground removal relies on temporal disagreement. Do not use
                # unconstrained local flow that could align moving people.
                info["local_refinement"]="disabled-to-preserve-motion-evidence"
            live_preview.publish(warped,f'Stack · aligned frame {k+1}/{len(transforms)}',reference=target,mask=mask,linear=raw_paths is not None,detail='Reference (left) · registered frame (right)')
            aligned.append((i,warped,mask,info))
        except (ValueError,cv.error,np.linalg.LinAlgError) as exc:
            rejected.append({"source":group[i],"reason":str(exc)})
    if rejected and not partial:raise ValueError("Rejected stack frames: "+str(rejected))
    if len(group)>1 and len(aligned)<2 and not partial:
        raise ValueError("No usable repeated exposure")
    progress.segment('Merge repeated observations',.80,.96,purpose)
    linear,stats=stack_merge.merge(aligned,ref,purpose,linear_input=raw_paths is not None,store=store)
    return linear,target,{"sources":group,"reference":group[ref],"rejected":rejected,
                          "registration":[{"source":group[i],**info} for i,im,mask,info in aligned],"resources":store.report(),**stats}


def run(folder,output,report_path,preview,max_mp=24,mode="planar",quality="best",
        partial=False,crop=True,review_path=None,input_type="jpeg",decoder=None,purpose="noise_reduce"):
    paths=[Path(output),Path(report_path),Path(preview)]
    if len({p.resolve() for p in paths})!=3 or any(p.exists() for p in paths):
        raise ValueError("Use distinct new output paths")
    if paths[0].suffix.lower()!=".png" or paths[2].suffix.lower()!=".png":
        raise ValueError("Stack merging produces SDR PNG")
    if purpose not in stack_merge.PURPOSES:raise ValueError("Invalid stack purpose")
    if input_type not in ("jpeg","raw") or mode not in ("planar","cylindrical","spherical") or quality not in ("best","fast") or not 1<=max_mp<=200:
        raise ValueError("Invalid stack processing settings")
    if decoder is None:decoder=Path(__file__).parent/"native/hdrer-raw-decode"
    if input_type=="raw" and review_path:raise ValueError("RAW group editing is not available")
    report={"status":"rendering","workflow":"stack_merge","stack_purpose":purpose,"input_type":input_type,
            "radiance_model":"developed linear RAW to SDR" if input_type=="raw" else "assumed sRGB to SDR",
            "groups":[],"warnings":[]}
    try:
        with tempfile.TemporaryDirectory(prefix="hdrer-stack-",dir=paths[0].parent) as tmp:
            root=Path(tmp);raw_paths=None
            progress.phase('Inspect source photos',0,.20)
            if input_type=="raw":
                inventory,raw_paths=raw_inventory(folder,root,decoder,max_mp,partial)
            else:
                inventory=analyze.analyze(folder)
                if review_path:inventory=review.load(inventory,review_path)
            groups=inventory["groups"]
            if not groups or not any(len(g)>1 for g in groups):
                raise ValueError("At least one viewing angle must contain repeated photos")
            if (inventory["ambiguous"] or inventory["rejected"]) and not partial:
                raise ValueError("Review ambiguous groups or unreadable photos before rendering")
            report.update(source_images=inventory.get("original_images",inventory["images"]),
                          duplicates=inventory["duplicates"],rejected=inventory["rejected"])
            report["warnings"]+=inventory["warnings"]
            files=[];features=[];proxies=[]
            for i,group in enumerate(groups):
                progress.phase(f'Angle {i+1} of {len(groups)}',.20+.52*i/len(groups),.20+.52*(i+1)/len(groups),f'{len(group)} frames')
                print(f"Merge angle {i+1}/{len(groups)}",flush=True)
                scratch=tempfile.TemporaryDirectory(prefix='angle-',dir=root)
                store=frame_store.Store(scratch.name)
                linear,target,stats=group_merge(inventory,group,raw_paths,quality,partial,max_mp,purpose,store)
                live_preview.publish(linear,f'Angle {i+1}/{len(groups)} · merged stack',linear=True,force=True)
                progress.segment('Save merged angle',.96,1)
                h,w=target.shape[:2]
                report["groups"].append(stats)
                if len(group)==1:report["warnings"].append(f"Angle {i+1} has one frame; no temporal merge")
                path=root/f"view-{i}.npz"
                frame_store.require_disk(root,linear.nbytes+h*w*2)
                np.savez(path,hdr=linear,mask=store.mask((h,w)))
                files.append(path)
                features.append(hdrer.proxy(target) if len(groups)>1 else (None,None,None,(w,h)))
                if mode!="planar" and len(groups)>1:proxies.append(registration.proxy(target,1200)[0])
                del linear,target
                scratch.cleanup()
            if not any(g["aligned_frames"]>1 for g in report["groups"]):
                raise ValueError("No angle retained multiple usable frames")
            if len(files)==1:
                with np.load(files[0]) as data:
                    im,mask=data["hdr"],data["mask"]
                if im.shape[0]*im.shape[1]>max_mp*1e6:raise ValueError('Output exceeds configured megapixel limit; increase output limit or use automatic')
                report["geometry"]={"mode":"single-angle"}
            else:
                im,mask=stitch_auto.compose_views(files,features,proxies,max_mp,mode,quality,root,report)
            progress.phase('Crop and encode SDR result',.94,.98)
            x0,y0,x1,y1=stitch_auto.crop_bounds(mask,crop)
            output16=frame_store.Store(root/"output").array((y1-y0,x1-x0,3),np.uint16)
            for y in range(y0,y1,128):
                progress.update('Encode 16-bit image',y-y0,y1-y0,'Image rows')
                end=min(y+128,y1)
                output16[y-y0:end-y0]=stitch_auto.encode(im[y:end,x0:x1])
            live_preview.publish(output16,'Merged stack · final SDR preview',force=True)
            progress.update('Write PNG master')
            if not cv.imwrite(str(paths[0]),output16):raise ValueError("Cannot encode master")
            progress.phase('Generate preview and report',.98,.99)
            h,w=output16.shape[:2]
            scale=min(1.,1600/max(h,w))
            small=cv.resize(output16,(max(1,round(w*scale)),max(1,round(h*scale))),interpolation=cv.INTER_AREA) if scale<1 else output16
            if not cv.imwrite(str(paths[2]),small):raise ValueError("Cannot encode preview")
            report.update(status="completed",dimensions=[w,h],crop=[x0,y0,x1,y1],
                          coverage_fraction=float(mask.mean()),output_coverage=float(mask[y0:y1,x0:x1].mean()))
            report["warnings"].append("Temporal consensus is heuristic; persistent foreground, fixed-pattern noise and blur may remain. Per-angle exposure compensation is not applied.")
    except Exception as exc:
        report.update(status="failed",error=str(exc));raise
    finally:paths[1].write_text(json.dumps(report,allow_nan=False,indent=2))
    return report


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("folder");p.add_argument("-o","--output",required=True)
    p.add_argument("--report",required=True);p.add_argument("--preview",required=True)
    p.add_argument("--max-mp",type=int,default=24)
    p.add_argument("--quality",choices=["best","fast"],default="best")
    p.add_argument("--projection",choices=["planar","cylindrical","spherical"],default="planar")
    p.add_argument("--input-type",choices=["jpeg","raw"],default="jpeg")
    p.add_argument("--decoder",default=str(Path(__file__).parent/"native/hdrer-raw-decode"))
    p.add_argument("--allow-partial",action="store_true");p.add_argument("--no-crop",action="store_true")
    p.add_argument("--review")
    p.add_argument("--purpose",choices=stack_merge.PURPOSES,default="noise_reduce")
    a=p.parse_args();performance.configure(cv)
    if not 1<=a.max_mp<=200:p.error("Invalid pixel limit")
    try:run(a.folder,a.output,a.report,a.preview,a.max_mp,a.projection,a.quality,a.allow_partial,
            not a.no_crop,a.review,a.input_type,a.decoder,a.purpose)
    except (ValueError,OSError,cv.error,MemoryError,np.linalg.LinAlgError) as exc:print(str(exc),file=sys.stderr);return 1
    return 0


if __name__=="__main__":sys.exit(main())
