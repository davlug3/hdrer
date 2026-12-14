"""Photo workflow selection; never silently label SDR as reconstructed HDR."""
WORKFLOWS=("auto","photo_stitch","hdr_merge","hdr_stitch")


def infer(report, groups=None):
    groups=report["groups"] if groups is None else groups
    if not groups:
        return {"workflow":None,"reason":"No analyzed viewing angles"}
    bracket=False
    uncertain=False
    for group in groups:
        if len(group)<2:
            continue
        levels=[report["metadata"][i]["exposure"].get("log2_relative_signal_proxy") for i in group]
        known=[x for x in levels if x is not None]
        if len(known)>=2 and max(known)-min(known)>=.5:
            bracket=True
        else:
            uncertain=True
    if bracket:
        return {"workflow":"hdr_merge" if len(groups)==1 else "hdr_stitch",
                "reason":"Exposure variations detected within viewing angles"}
    if uncertain:
        return {"workflow":None,"reason":"Similar views lack clear exposure variation; choose Photo Stitching or an HDR workflow"}
    return {"workflow":"photo_stitch" if len(groups)>1 else None,
            "reason":"Separate overlapping views with no bracket groups" if len(groups)>1 else "At least two photos are needed"}


def choose(requested, input_type, report, groups=None):
    if requested not in WORKFLOWS:
        raise ValueError("Invalid workflow")
    if input_type=="raw":
        if requested=="photo_stitch":
            raise ValueError("Ordinary photo stitching currently supports JPEG/PNG; develop RAW photos first")
        return "hdr_stitch" if requested=="auto" else requested
    groups=report["groups"] if groups is None else groups
    if requested=="auto":
        decision=infer(report,groups)
        if decision["workflow"] is None:
            raise ValueError(decision["reason"])
        requested=decision["workflow"]
    if requested=="photo_stitch":
        if len(report["images"])<2:
            raise ValueError("Photo stitching requires at least two overlapping photos")
    elif requested=="hdr_merge":
        if len(groups)!=1 or len(groups[0])<2:
            raise ValueError("HDR Merge requires one reviewed angle with at least two exposures")
    elif len(groups)<2:
        raise ValueError("HDR Stitching requires at least two viewing angles; use HDR Merge for one angle")
    return requested
