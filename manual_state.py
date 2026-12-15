"""Manual stage state and invalidation, usable by the lightweight Studio server."""
import json
import os
from pathlib import Path
import re
import shutil

STAGES=("register","calibrate","merge","geometry","blend","master","preview")
RESPONSES=("calibrated","srgb")


def completed(attempt):
    root=Path(attempt)/"manual"
    result=[]
    for stage in STAGES:
        if not (root/stage/"done.json").is_file():break
        result.append(stage)
    return result


def remove(path):
    if path.is_symlink() or path.is_file():path.unlink(missing_ok=True)
    elif path.is_dir():shutil.rmtree(path)


def invalidate(attempt,stage):
    """Remove generated downstream files only, after explicit user confirmation.

    Delete downstream markers first, in reverse order. An interrupted
    invalidation cannot present a later stage as complete after its inputs
    are removed. Earlier stage artifacts and imported originals are untouched.
    """
    attempt=Path(attempt)
    index=STAGES.index(stage)
    root=attempt/"manual"
    for step in reversed(STAGES[index:]):
        (root/step/"done.json").unlink(missing_ok=True)
    # Remove only known output names. Previous downloaded copies are unaffected.
    for path in attempt.iterdir():
        if re.fullmatch(r"export-[0-9a-f]{8}\.(?:hdr|exr|png|tiff|jpg)",path.name):
            remove(path)
    for name in ("preview.png","report.json"):
        remove(attempt/name)
    if index<=STAGES.index("master"):remove(attempt/"panorama.hdr")
    for step in reversed(STAGES[index:]):
        remove(root/step)
        remove(root/("pending-"+step))
    invalidate_diagnostics(attempt/"diagnostics",index)


def invalidate_diagnostics(directory,index):
    if not directory.is_dir():return
    if index==0:
        remove(directory)
        return
    def stage_index(label):
        if label=="reference" or label.startswith(("source-","aligned-")):return 0
        if label in ("merged","srgb"):return 2
        if label in ("panorama-linear","panorama-tone"):return 4
        if label=="final-preview":return 6
        return 0
    path=directory/"manifest.json"
    if not path.is_file():return
    data=json.loads(path.read_text())
    kept=[s for s in data["stages"] if stage_index(s["id"])<index]
    keep={r["file"] for s in kept for r in s["regions"].values()}
    data["stages"]=kept
    if index<=1:data["curves"]=None
    data["warnings"]=[]
    data["bytes"]=sum((directory/name).stat().st_size for name in keep
                      if Path(name).name==name and (directory/name).is_file())
    temp=directory/".manifest.tmp"
    temp.write_text(json.dumps(data,allow_nan=False))
    os.replace(temp,path)
    for image in directory.glob("*.png"):
        if image.name not in keep:remove(image)
