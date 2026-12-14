"""Photo workflow selection; never silently label SDR as reconstructed HDR."""
WORKFLOWS=("auto","photo_stitch","hdr_merge","hdr_stitch","denoise")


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
    if len(groups)==1 and len(groups[0])>=2:
        levels=[report['metadata'][i]['exposure'].get('log2_relative_signal_proxy') for i in groups[0]]
        if all(x is not None for x in levels) and max(levels)-min(levels)<=.35:
            return {'workflow':'denoise','reason':'Repeated angle with similar recorded exposures'}
    if uncertain:
        return {"workflow":None,"reason":"Similar views lack clear exposure variation; choose Noise Reduction, Photo Stitching or HDR Merge"}
    return {"workflow":"photo_stitch" if len(groups)>1 else None,
            "reason":"Separate overlapping views with no bracket groups" if len(groups)>1 else "At least two photos are needed"}


def choose(requested, input_type, report, groups=None):
    if requested not in WORKFLOWS:
        raise ValueError("Invalid workflow")
    if input_type=="raw":
        if requested in ("photo_stitch","denoise"):
            raise ValueError("Photo Stitching and Noise Reduction currently support JPEG/PNG; develop RAW photos first")
        return "raw_auto" if requested=="auto" else requested
    groups=report["groups"] if groups is None else groups
    if requested=="auto":
        decision=infer(report,groups)
        if decision["workflow"] is None:
            raise ValueError(decision["reason"])
        requested=decision["workflow"]
    if requested=="photo_stitch":
        if len(report["images"])<2:
            raise ValueError("Photo stitching requires at least two overlapping photos")
    elif requested in ("hdr_merge","denoise"):
        if len(groups)!=1 or len(groups[0])<2:
            raise ValueError("This workflow requires one reviewed angle with at least two photos")
    elif len(groups)<2:
        raise ValueError("HDR Stitching requires at least two viewing angles; use HDR Merge for one angle")
    return requested
