"""Photo workflow selection; never silently label SDR as reconstructed HDR."""
WORKFLOWS=("auto","photo_stitch","hdr_merge","hdr_stitch","stack_merge","denoise")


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
    repeated=[g for g in groups if len(g)>1]
    if repeated:
        levels=[[report["metadata"][i]["exposure"].get("log2_relative_signal_proxy") for i in g] for g in repeated]
        if all(all(x is not None for x in row) and max(row)-min(row)<=.35 for row in levels):
            return {"workflow":"stack_merge","reason":"Repeated similar-exposure frames within angles; merge each stack before stitching"}
    if uncertain:
        return {"workflow":None,"reason":"Similar views lack clear exposure variation; choose Stack Merge, Photo Stitching or HDR Merge"}
    return {"workflow":"photo_stitch" if len(groups)>1 else None,
            "reason":"Separate overlapping views with no bracket groups" if len(groups)>1 else "At least two photos are needed"}


def choose(requested, input_type, report, groups=None):
    if requested not in WORKFLOWS:
        raise ValueError("Invalid workflow")
    if input_type=="raw":
        if requested=="photo_stitch":
            raise ValueError("Ordinary Photo Stitching currently supports JPEG/PNG; RAW Stack Merge can combine repeated RAW angles")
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
    elif requested in ("denoise","stack_merge"):
        if not any(len(g)>1 for g in groups):
            raise ValueError("Stack Merge needs at least one repeated viewing angle")
    elif requested=="hdr_merge":
        if len(groups)!=1 or len(groups[0])<2:
            raise ValueError(f"HDR Merge needs exactly one angle with at least two photos; found {len(groups)} angles. Select HDR Stitching for multiple bracketed angles, or Automatic.")
    elif len(groups)<2:
        raise ValueError("HDR Stitching requires at least two viewing angles; use HDR Merge for one angle")
    return requested
