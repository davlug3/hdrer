"""Manual HDR pipeline: explicit durable stage boundaries, no implicit downstream work."""
import argparse
import json
import os
from pathlib import Path
import shutil
import sys

import cv2 as cv
import numpy as np

import auto
import checkpoint
import diagnostics
import display_tone
import frame_store
import hdrer
import live_preview
import multiband
import panorama_geometry
import performance
import progress
import projection
import radiance
import registration
import review
import seams
import stitch_auto
import tiles

from manual_state import STAGES, RESPONSES


def read(path):
    return json.loads(Path(path).read_text())


def write(path,data):
    path=Path(path)
    tmp=path.with_suffix(".tmp")
    tmp.write_text(json.dumps(data,allow_nan=False))
    os.replace(tmp,path)


def aligned_at(root,index):
    directory=root/"register"/str(index)
    entry=read(directory/"entry.json")
    aligned=[(i,np.load(directory/f"image-{i}.npy",mmap_mode="r"),
              np.load(directory/f"mask-{i}.npy",mmap_mode="r"),info)
             for i,info in entry["accepted"]]
    return entry,aligned


def move_array(array,destination):
    array.flush()
    os.replace(array.filename,destination)


def register(root,out,report,groups,times,settings,capture):
    for index,group in enumerate(groups):
        progress.phase(f"Angle {index+1} of {len(groups)}",index/len(groups),(index+1)/len(groups))
        directory=out/str(index);directory.mkdir()
        store=frame_store.Store(directory/"scratch")
        ims=store.load([report["images"][i] for i in group],hdrer.read_image)
        progress.segment("Choose reference and match features",.15,.35)
        ref,transforms,rejected=registration.plan(ims)
        inspect=capture if settings.get("diagnostic_angle")==report["groups"].index(group)+1 else None
        diagnostics.safely(inspect,"capture","reference",f"Original reference (photo {group[ref]+1})",ims[ref])
        accepted=[]
        progress.segment("Align exposure frames",.35,.95)
        for k,(i,(H,info)) in enumerate(sorted(transforms.items())):
            progress.step(f"Frame {k+1} of {len(transforms)}",k/len(transforms),(k+1)/len(transforms))
            diagnostics.safely(inspect,"capture",f"source-{group[i]+1}",f"Original photo {group[i]+1}",ims[i],space="source")
            try:
                if i==ref:
                    warped,mask=ims[i],store.mask(ims[ref].shape[:2])
                else:
                    warped,mask=store.warp(ims[i],ims[ref],H)
                live_preview.publish(warped,f"Angle {index+1} · registered photo {group[i]+1}",reference=ims[ref],mask=mask,force=True)
                diagnostics.safely(inspect,"capture",f"aligned-{group[i]+1}",f"Registered photo {group[i]+1}",warped,mask=mask)
                info={**info,"valid_fraction":float(mask.mean())}
                move_array(warped,directory/f"image-{i}.npy")
                move_array(mask,directory/f"mask-{i}.npy")
                accepted.append([i,info])
            except (ValueError,cv.error,np.linalg.LinAlgError) as exc:
                rejected.append({"index":i,"reason":str(exc)})
            finally:
                if i!=ref:ims[i]=None
                warped=mask=None
                store.prune(ims)
        if not accepted or not any(i==ref for i,_ in accepted):
            raise ValueError("Reference registration failed")
        if rejected and not settings["partial"]:
            raise ValueError("Bracket registration rejected sources; inspect log")
        write(directory/"entry.json",{"sources":group,"reference":ref,"accepted":accepted,"rejected":rejected})
        del ims
        shutil.rmtree(store.root)


def calibrate(root,out,report,groups,times,settings,capture):
    progress.phase("Calibrate camera response",0,.99)
    for index,group in enumerate(groups):
        entry,aligned=aligned_at(root,index)
        distinct={}
        for item in aligned:distinct.setdefault(float(times[group[item[0]]]),item)
        if len(distinct)>=2:
            crf=radiance.calibrate(list(distinct.values()),times[group])
            np.save(out/"response.npy",crf)
            if capture:
                alt=diagnostics.srgb_curve(crf)
                capture.curves={"calibrated":crf[:,0,:].tolist(),"srgb":alt[:,0,:].tolist(),
                    "channels":["B","G","R"],"normalization":"Common code-128 midpoint"}
                capture.publish()
            return
    raise ValueError("No registered bracket with two distinct exposure times")


def merge(root,out,report,groups,times,settings,capture):
    crf=np.load(root/"calibrate/response.npy",allow_pickle=False)
    method=settings.get("response_method","calibrated")
    if method not in RESPONSES:raise ValueError("Unknown camera response method")
    selected=diagnostics.srgb_curve(crf) if method=="srgb" else crf
    entries=[]
    for index,group in enumerate(groups):
        progress.phase(f"Angle {index+1} of {len(groups)}",index/len(groups),(index+1)/len(groups))
        entry,aligned=aligned_at(root,index)
        store=frame_store.Store(out/f"scratch-{index}")
        progress.segment("Merge scene-linear HDR",0,.95)
        hdr,mask,quality=radiance.merge(aligned,times[group],selected,entry["reference"],store=store)
        inspect=capture if settings.get("diagnostic_angle")==report["groups"].index(group)+1 else None
        diagnostics.safely(inspect,"compare_response",aligned,times[group],crf,entry["reference"],hdr,mask,method=method)
        live_preview.publish(hdr,f"Angle {index+1} · merged HDR",mask=mask,linear=True,force=True)
        frame_store.require_disk(out,hdr.nbytes+mask.nbytes)
        np.savez(out/f"{index}.npz",hdr=hdr,mask=mask)
        entries.append({**entry,**quality,"response_method":method})
        del hdr,mask,aligned
        shutil.rmtree(store.root)
    write(out/"angles.json",entries)


def geometry(root,out,report,groups,times,settings,capture):
    progress.phase("Solve panorama geometry",0,.99)
    mode=settings["projection"]
    if len(groups)==1:mode="planar"
    elif mode=="auto":mode="spherical"
    sizes=[];features=[];proxies=[]
    for index,_ in enumerate(groups):
        entry,aligned=aligned_at(root,index)
        im=next(im for i,im,_,_ in aligned if i==entry["reference"])
        sizes.append((im.shape[1],im.shape[0]))
        if mode!="planar":
            gray,_=registration.proxy(im,1200);proxies.append(gray)
        features.append(hdrer.proxy(im) if len(groups)>1 else (None,None,None,sizes[-1]))
    if mode!="planar":
        try:
            _,Ks,Rs,rois,info=projection.solve(proxies,sizes,mode,True)
            write(out/"solution.json",{"mode":mode,"sizes":sizes,"K":[k.tolist() for k in Ks],
                "R":[r.tolist() for r in Rs],"rois":[list(roi) for roi in rois],"info":info})
            return
        except projection.GeometryError as exc:
            if settings["projection"]!="auto" or os.environ.get("HDRER_FOCAL_RATIO"):raise
            print(f"Automatic projection: spherical rejected ({exc}); trying planar",flush=True)
            reason=str(exc)
    else:reason=None
    transforms,loops,anchor=panorama_geometry.solve(features)
    from canvas_limits import prepare_planar
    transforms,_,_,_,w,h=prepare_planar(features,transforms,settings["mp"] or 200,"Planar panorama")
    write(out/"solution.json",{"mode":"planar","sizes":sizes,"H":[h.tolist() for h in transforms],
        "info":{"mode":"planar-verified-tree","anchor":anchor,"loop_disagreement":loops,"canvas":[w,h],
                "rotational_rejection":reason}})


def blend(root,out,report,groups,times,settings,capture):
    progress.phase("Blend panorama",0,.95)
    sol=read(root/"geometry/solution.json")
    files=[root/"merge"/f"{i}.npz" for i in range(len(groups))]
    work=out/"scratch";work.mkdir()
    best=settings["quality"]=="best"
    tile=frame_store.tile_size()
    limit=settings["mp"] or 200
    if sol["mode"]=="planar":
        features=[(None,None,None,tuple(s)) for s in sol["sizes"]]
        transforms=[np.asarray(h,np.float64) for h in sol["H"]]
        if best:
            try:files,sol["info"]["seams"]=seams.optimize(files,features,transforms,work)
            except (ValueError,cv.error,MemoryError) as exc:sol["info"]["seams"]={"mode":"feather-fallback","reason":str(exc)}
            hdr,mask=multiband.compose(files,features,transforms,limit,work,tile=tile)
        else:hdr,mask=tiles.compose(files,features,transforms,limit,work,tile=tile)
    else:
        Ks=[np.asarray(k,np.float32) for k in sol["K"]]
        Rs=[np.asarray(r,np.float32) for r in sol["R"]]
        warper=cv.PyRotationWarper(sol["mode"],float(sol["info"]["warp_scale"]))
        hdr,mask=projection.compose(files,(warper,Ks,Rs,[tuple(r) for r in sol["rois"]],sol["info"]),limit,work,
            seam_mode="graphcut" if best else "feather",tile_size=tile,blend_mode="multiband" if best else "feather")
    coverage=float(mask.mean())
    if coverage<.20:raise ValueError("Panorama has insufficient valid coverage")
    crop=None
    if settings["crop"]:
        crop=stitch_auto.crop_bounds(mask,True)
        x0,y0,x1,y1=crop;hdr,mask=hdr[y0:y1,x0:x1],mask[y0:y1,x0:x1]
    key=display_tone.exposure_key(hdr,mask)
    diagnostics.safely(capture,"capture","panorama-linear","Stitched HDR · fixed exposure",hdr,mask=mask,key=key,linear=True,space="panorama")
    diagnostics.safely(capture,"capture","panorama-tone","Stitched HDR · tone mapped",hdr,mask=mask,key=key,space="panorama")
    live_preview.publish(hdr,"Blended panorama",mask=mask,linear=True,force=True)
    store=frame_store.Store(out/"persist")
    h=store.put(hdr);m=store.put(mask)
    move_array(h,out/"hdr.npy");move_array(m,out/"mask.npy")
    write(out/"blend.json",{"geometry":sol["info"],"coverage_before_crop":coverage,
          "coverage_fraction":float(mask.mean()),"crop":crop,"dimensions":[hdr.shape[1],hdr.shape[0]]})
    del hdr,mask,h,m
    shutil.rmtree(work);shutil.rmtree(store.root)


def master(root,out,report,groups,times,settings,capture):
    hdr=np.load(root/"blend/hdr.npy",mmap_mode="r")
    progress.phase("Write HDR master",0,.99)
    frame_store.require_disk(out,hdr.shape[0]*hdr.shape[1]*5)
    hdrer.output(out/"panorama.hdr",hdr,True)


def preview(root,out,report,groups,times,settings,capture):
    hdr=np.load(root/"blend/hdr.npy",mmap_mode="r")
    mask=np.load(root/"blend/mask.npy",mmap_mode="r")
    progress.phase("Generate preview and report",0,.99)
    mapped=auto.tone_map(hdr,mask,frame_store.Store(out/"scratch"))
    diagnostics.safely(capture,"capture","final-preview","Final PNG preview",mapped,mask=mask,space="panorama")
    frame_store.require_disk(out,mapped.nbytes)
    if not cv.imwrite(str(out/"preview.png"),mapped):raise ValueError("Preview encoding failed")
    del mapped
    shutil.rmtree(out/"scratch")


def run(project,attempt,stage):
    project=Path(project);attempt=Path(attempt)
    root=attempt/"manual";root.mkdir(exist_ok=True)
    config=read(attempt/"manual-config.json")
    settings={**config["settings"],"response_method":config.get("response_method","calibrated")}
    performance.configure(cv)
    index=STAGES.index(stage)
    for prerequisite in STAGES[:index]:
        if not (root/prerequisite/"done.json").is_file():raise ValueError(f"Run {prerequisite} first")
    if (root/stage/"done.json").exists():raise ValueError("Stage already completed")
    report=auto.analyze.analyze(project/"input") if stage=="register" else read(root/"register/report.json")
    if stage=="register":
        if config.get("review") is not None:report=review.apply(report,config["review"])
        if (report["ambiguous"] or report["rejected"]) and not settings["partial"]:
            raise ValueError("Review ambiguous or rejected photos first")
        from workflows import choose
        choose(config["workflow"],"jpeg",report)
    times=auto.exposure_schedule(report["metadata"])
    groups=sorted(report["groups"],key=lambda g:-len(set(times[g])))
    capture=None
    if settings.get("diagnostic_angle"):
        # Existing crops must survive each independently launched worker.
        os.environ["HDRER_DIAGNOSTICS_RETRY"]="1"
        try:capture=diagnostics.Capture(attempt/"diagnostics")
        except OSError as exc:print(f"Diagnostics unavailable: {exc}",flush=True)
    tmp=root/("pending-"+stage)
    if tmp.exists():shutil.rmtree(tmp)
    tmp.mkdir()
    try:
        if stage=="register":write(tmp/"report.json",report)
        globals()[stage](root,tmp,report,groups,times,settings,capture)
        write(tmp/"done.json",{"stage":stage})
        # Publish result files before the completion marker becomes visible.
        if stage in ("master","preview"):
            name="panorama.hdr" if stage=="master" else "preview.png"
            os.replace(tmp/name,attempt/name)
        if stage=="preview":
            result={**report,**read(root/"blend/blend.json"),"status":"completed","workflow":config["workflow"],
                    "render_groups":read(root/"merge/angles.json"),"manual_stages":list(STAGES),
                    "response_method":settings["response_method"]}
            write(attempt/"report.json",result)
        os.replace(tmp,root/stage)
        progress.update("Stage completed",1,1,stage)
    finally:
        if tmp.exists():shutil.rmtree(tmp)


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("project");p.add_argument("attempt");p.add_argument("stage",choices=STAGES)
    a=p.parse_args()
    try:run(a.project,a.attempt,a.stage)
    except (OSError,ValueError,KeyError,TypeError,cv.error,MemoryError,np.linalg.LinAlgError) as exc:
        print(f"Manual HDR: {exc}",file=sys.stderr);sys.exit(1)
