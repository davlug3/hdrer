"""Pinhole focal-length estimation from frontoparallel measured targets.

The result is focal pixels / image diagonal, invariant to uniform resizing.
It does not estimate lens distortion or principal point.
"""
import math
import statistics

DIAGONAL_35=math.hypot(36,24)


def positive(value,label,maximum=1e8):
    if isinstance(value,bool):raise ValueError(f"Invalid {label}")
    try:n=float(value)
    except (ValueError,TypeError,OverflowError):raise ValueError(f"Invalid {label}") from None
    if not math.isfinite(n) or not 0<n<=maximum:raise ValueError(f"Invalid {label}")
    return n


def check_ratio(ratio):
    if not math.isfinite(ratio) or not .15<=ratio<=20:
        raise ValueError("Focal length is outside the supported rectilinear camera range")
    return ratio


def fit(object_mm,samples,distance_mode="absolute"):
    if distance_mode not in ("absolute","relative"):raise ValueError("Invalid distance mode")
    size=positive(object_mm,"object dimension",1e5)
    if not isinstance(samples,list) or not 3<=len(samples)<=20:
        raise ValueError("Measure 3–20 photos at distinct distances")
    rows=[]
    motion_warnings=[]
    for row in samples:
        if not isinstance(row,dict):raise ValueError("Invalid calibration sample")
        value=row.get("distance_mm")
        if distance_mode=="relative" and not isinstance(value,bool) and value in (0,"0"):
            z=0.
        else:z=positive(value,"distance")
        w=positive(row.get("width"),"image width",100000)
        h=positive(row.get("height"),"image height",100000)
        span=positive(row.get("span_px"),"measured pixel span",100000)
        diagonal=math.hypot(w,h)
        if span<50 or span>diagonal*.85:raise ValueError("Target span must be at least 50 pixels and below 85% of image diagonal")
        sample={"distance_mm":z,"width":w,"height":h,"span_px":span}
        capture_source=row.get("capture_source","manual")
        if capture_source not in ("manual","imported","browser-camera"):
            raise ValueError("Invalid calibration capture source")
        if "capture_source" in row:sample["capture_source"]=capture_source
        motion=row.get("motion")
        if motion is not None:
            if capture_source!="browser-camera" or not isinstance(motion,dict):
                raise ValueError("Motion readings must accompany a live camera capture")
            measured={}
            for key,limit,threshold in (("orientation_drift_deg",180.001,3.),
                                        ("rotation_rate_deg_s",10000.,8.),
                                        ("linear_accel_m_s2",1000.,.5)):
                value=motion.get(key)
                if value is None:measured[key]=None;continue
                if isinstance(value,bool) or not isinstance(value,(int,float)) or not math.isfinite(value) or not 0<=value<=limit:
                    raise ValueError("Invalid motion reading")
                measured[key]=float(value)
                if value>threshold:
                    label={"orientation_drift_deg":"orientation drift","rotation_rate_deg_s":"rotation rate","linear_accel_m_s2":"linear acceleration"}[key]
                    motion_warnings.append(f"Measurement {len(rows)+1}: high {label} ({value:.1f}); consider retaking it.")
            sample["motion"]=measured
        rows.append(sample)
    known_sources={r.get("capture_source") for r in rows}
    if "browser-camera" in known_sources and "imported" in known_sources:
        raise ValueError("Do not mix browser camera frames with imported photos; lens/crop may differ")
    rows.sort(key=lambda s:s["distance_mm"])
    zs=[s["distance_mm"] for s in rows]
    if len(set(zs))<3:
        raise ValueError("Use at least three distinct depths")
    if distance_mode=="relative" and zs[0]!=0:
        raise ValueError("Relative Z must start at 0 mm; subsequent values are movements away from the target")
    aspects=[max(s["width"],s["height"])/min(s["width"],s["height"]) for s in rows]
    if max(aspects)/min(aspects)>1.01:raise ValueError("Use the same camera aspect ratio and crop for every photo")
    # z = (f_px / diagonal) * size * (diagonal / span_px) + offset
    xs=[math.hypot(s["width"],s["height"])/s["span_px"] for s in rows]
    xm,zm=statistics.mean(xs),statistics.mean(zs)
    variance=sum((x-xm)**2 for x in xs)
    if variance<=1e-12:raise ValueError("Target size did not change enough")
    slope=sum((x-xm)*(z-zm) for x,z in zip(xs,zs))/variance
    ratio=check_ratio(slope/size)
    offset=zm-slope*xm
    nearest=zs[0]-offset
    if nearest<=0 or zs[-1]-zs[0]<.3*nearest:
        raise ValueError("Use depths spanning at least 30% of the estimated nearest distance")
    if distance_mode=="absolute" and abs(offset)>max(50.,zs[0]*.10):
        raise ValueError("Estimated distance-origin offset is too large; verify distances and fixed zoom/focus")
    errors=[abs(z-(slope*x+offset)) for x,z in zip(xs,zs)]
    rms=math.sqrt(statistics.mean(e*e for e in errors))
    relative=max(e/max(1.,z-offset) for z,e in zip(zs,errors))
    if rms>.03*(zs[-1]-zs[0]) or relative>.05:
        raise ValueError("Measurements disagree; remeasure the target endpoints and distances")
    return {"source":"measured-target","ratio":ratio,"equivalent_mm":ratio*DIAGONAL_35,
            "offset_mm":offset,"rms_mm":rms,"max_relative_error":relative,
            "object_mm":size,"samples":rows,"distance_mode":distance_mode,"nearest_distance_mm":nearest,
            "motion_warnings":motion_warnings}


def validate(data):
    if data is None:return {"source":"auto"}
    if not isinstance(data,dict):raise ValueError("Invalid focal length settings")
    source=data.get("source","auto")
    if source=="auto":return {"source":"auto"}
    if source=="measured-target":return fit(data.get("object_mm"),data.get("samples"),data.get("distance_mode","absolute"))
    value=positive(data.get("value"),"focal length")
    if source=="equivalent-mm":ratio=value/DIAGONAL_35
    elif source=="physical-mm":
        diagonal=positive(data.get("sensor_diagonal_mm"),"active sensor diagonal",100)
        ratio=value/diagonal
    elif source=="pixels":
        w=positive(data.get("width"),"reference image width",100000)
        h=positive(data.get("height"),"reference image height",100000)
        ratio=value/math.hypot(w,h)
    else:raise ValueError("Invalid focal length source")
    result={"source":source,"value":value,"ratio":check_ratio(ratio),"equivalent_mm":ratio*DIAGONAL_35}
    if source=="physical-mm":result["sensor_diagonal_mm"]=diagonal
    if source=="pixels":result.update(width=w,height=h)
    return result
