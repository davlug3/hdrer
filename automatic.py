"""Automatic experimental planar HDR rendering from unordered JPEG/PNG captures."""
import argparse
import json
import math
from pathlib import Path
import sys
import tempfile

import cv2 as cv
import numpy as np

import analyze
import hdrer
import panorama
import photometry
import radiance
import registration


def small(image,limit=1600):
    h,w=image.shape[:2]
    s=min(1.,limit/max(h,w))
    result=cv.resize(image,(max(1,round(w*s)),max(1,round(h*s))),
                     interpolation=cv.INTER_AREA) if s<1 else image.copy()
    return result,np.diag([result.shape[1]/w,result.shape[0]/h,1.])


def nominal_times(records):
    # Use shutter only when camera, aperture and ISO are known and common.
    signatures=[]
    times=[]
    for r in records:
        t=r["tags"]
        e=r["exposure"]
        signature=(t.get("Make"),t.get("Model"),t.get("LensModel"),
                   e["f_number"],e["iso"],t.get("WhiteBalance"))
        if any(v is None for v in signature[:2]+signature[3:5]) or e["shutter_seconds"] is None:
            return None
        signatures.append(signature)
        times.append(e["shutter_seconds"])
    if any(s!=signatures[0] for s in signatures):
        return None
    return np.asarray(times,dtype=np.float64)


def render(folder, output, max_mp=48, tile=512, allow_estimated=False):
    output=Path(output).resolve()
    report_path=output.with_suffix(output.suffix+".json")
    if output.suffix.lower() not in (".hdr",".exr"):
        raise ValueError("HDR master must be .hdr or .exr")
    if output.exists() or report_path.exists():
        raise ValueError("Output or report already exists")
    if not output.parent.is_dir():
        raise ValueError("Output directory must exist")
    report=analyze.analyze(folder)
    groups=report["groups"]
    if not groups:
        raise ValueError("No usable photo groups")
    if report["ambiguous"]:
        report["warnings"].append("Ambiguous candidate groups kept separate")
    nominal=nominal_times(report["metadata"])
    if nominal is None and not allow_estimated:
        raise ValueError("Missing or incompatible exposure metadata; use --allow-estimated for explicitly approximate sRGB exposure reconstruction")
    with tempfile.TemporaryDirectory(prefix="hdrer-",dir=output.parent) as tmp:
        work=Path(tmp)
        refs=[]; scales=[]; registered=[]; chosen=[]
        # Register per group and persist intermediates, releasing each group.
        for g,group in enumerate(groups):
            print(f"Register group {g+1}/{len(groups)}",file=sys.stderr)
            ims=[hdrer.read_image(report["images"][i]) for i in group]
            ref,aligned,rejected=registration.register(ims)
            chosen.append(group[ref])
            proxy,S=small(ims[ref])
            refs.append(proxy); scales.append(S)
            paths=[]
            for i,im,mask,info in aligned:
                a,b=work/f"g{g}-{i}-image.npy",work/f"g{g}-{i}-mask.npy"
                np.save(a,im); np.save(b,mask)
                paths.append((group[i],a,b,info))
            registered.append((group[ref],paths))
            report.setdefault("registration",[]).append({
                "group":g,"reference":group[ref],
                "aligned":[{"image":group[i],**info} for i,_,_,info in aligned],
                "rejected":[{"image":group[x["index"]],"reason":x["reason"]} for x in rejected]})
            del ims,aligned
        if len(refs)>1:
            proxy_transforms,edges=panorama.solve(refs)
        else:
            proxy_transforms,edges=[np.eye(3)],[]
        transforms=[T@S for T,S in zip(proxy_transforms,scales)]
        # Return to native pixel scale of the graph root, rather than proxy resolution.
        root=next(i for i,T in enumerate(proxy_transforms) if np.allclose(T,np.eye(3)))
        transforms=[np.linalg.inv(scales[root])@T for T in transforms]
        report["panorama_edges"]=[{"a":i,"b":j,"overlap_proxy":q} for i,j,H,q in edges]
        def open_group(paths):
            return [(i,np.load(a,mmap_mode="r"),np.load(b,mmap_mode="r"),info)
                    for i,a,b,info in paths]
        times=None; crf=None
        if nominal is not None:
            times=nominal/np.median(nominal)
            # Calibrate once on the group with greatest usable exposure diversity.
            candidates=sorted(registered,key=lambda v:len(set(times[i] for i,*_ in v[1])),reverse=True)
            for ref,paths in candidates:
                # Debevec requires exposure diversity, so use one image per shutter time.
                unique={}
                for row in paths:
                    unique.setdefault(times[row[0]],row)
                if len(unique)<2:
                    continue
                try:
                    crf=radiance.calibrate(open_group(list(unique.values())),times)
                    break
                except (ValueError,cv.error) as exc:
                    report["warnings"].append(f"Response calibration candidate failed: {exc}")
        if crf is None:
            if not allow_estimated:
                raise ValueError("No calibrated response available; --allow-estimated enables approximate sRGB reconstruction")
            crf=photometry.srgb_lut()
            # Infer scales from overlaps rather than assuming unverified EXIF ratios.
            exposure_edges=[]
            for i,j,H,q in edges:
                h,w=refs[i].shape[:2]
                warped=cv.warpPerspective(refs[j],H,(w,h))
                mask=cv.warpPerspective(np.ones(refs[j].shape[:2],np.uint8),H,(w,h),
                                        flags=cv.INTER_NEAREST)>0
                try:
                    delta,info=photometry.exposure_delta(warped,refs[i],mask)
                    exposure_edges.append((j,i,delta,info["samples"]))
                except ValueError as exc:
                    report["warnings"].append(f"View exposure edge {j}/{i}: {exc}")
            if nominal is None:
                logs,residual=photometry.graph_exposures(len(refs),exposure_edges)
                times=np.full(len(report["images"]),np.nan)
                for k,(ref,paths) in enumerate(registered):
                    times[ref]=2.**logs[k]
                    aligned=open_group(paths)
                    target=next(im for i,im,_,_ in aligned if i==ref)
                    for i,im,mask,info in aligned:
                        if i==ref:
                            continue
                        try:
                            delta,_=photometry.exposure_delta(im,target,mask)
                            times[i]=times[ref]*2.**delta
                        except ValueError as exc:
                            report["warnings"].append(f"Exposure inference rejected image {i}: {exc}")
                    del aligned
                report["photometric_graph_residual_stops"]=residual
            else:
                report["warnings"].append("Using nominal shutter ratios with assumed sRGB response")
            report["radiance_model"]="estimated-srgb-not-camera-calibrated"
        else:
            report["radiance_model"]="shared-debevec-camera-response"
        views=[]
        for g,(ref,paths) in enumerate(registered):
            print(f"Merge HDR group {g+1}/{len(groups)}",file=sys.stderr)
            aligned=[r for r in open_group(paths) if np.isfinite(times[r[0]]) and times[r[0]]>0]
            if not aligned:
                raise ValueError(f"No usable exposures in group {g}")
            im,mask,quality=radiance.merge(aligned,times,crf,ref)
            a,b=work/f"view-{g}.npy",work/f"mask-{g}.npy"
            np.save(a,im); np.save(b,mask.astype(np.uint8)*255)
            views.append((a,b))
            report.setdefault("merge_quality",[]).append({"group":g,**quality})
            del im,mask,aligned
        print("Composite panorama tiles",file=sys.stderr)
        image,coverage,quality=panorama.composite(views,transforms,work,max_mp,tile)
        report["panorama_quality"]=quality
        report["status"]="experimental-planar-render"
        report["warnings"].append("Planar tree geometry and feather blending; no spherical projection or global bundle adjustment yet")
        hdrer.output(output,image,True)
        with report_path.open("x") as f:
            json.dump(report,f,indent=2,allow_nan=False)
    return report


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument("folder")
    p.add_argument("-o","--output",required=True)
    p.add_argument("--max-mp",type=float,default=48)
    p.add_argument("--tile",type=int,default=512)
    p.add_argument("--threads",type=int,default=2)
    p.add_argument("--allow-estimated",action="store_true")
    a=p.parse_args()
    if not math.isfinite(a.max_mp) or a.max_mp<=0 or not 64<=a.tile<=2048 or a.threads<1:
        p.error("Invalid resource limits")
    cv.setNumThreads(a.threads)
    try:
        render(a.folder,a.output,a.max_mp,a.tile,a.allow_estimated)
        print(a.output)
        return 0
    except (ValueError,OSError,cv.error,np.linalg.LinAlgError,MemoryError) as exc:
        print(f"hdrer auto: {exc}",file=sys.stderr)
        return 1


if __name__=="__main__":
    sys.exit(main())
