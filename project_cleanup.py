"""Remove only generated Studio files; never touch imported originals."""
from pathlib import Path
import re
import shutil

import resources

ATTEMPT=re.compile(r"[0-9a-f]{16}")


def remove(path):
    # Do not follow directory symlinks (including links to external photos).
    if path.is_symlink() or path.is_file():
        path.unlink(missing_ok=True)
    elif path.is_dir():
        shutil.rmtree(path)


def clean(root,state,mode):
    root=Path(root)
    if mode not in ("cache","restart"):
        raise ValueError("Choose cache cleanup or restart")
    if state.get("status") in ("analyzing","rendering","exporting"):
        raise ValueError("Stop processing before cleaning project storage")
    before,_=resources._allocated(root)
    for name in ("checkpoints","live-preview"):
        remove(root/name)
    renders=root/"renders"
    if mode=="restart":
        remove(renders)
        for name in ("thumbs","analysis.json","review.json","task.log","task-progress.json",
                     "task-progress.tmp","analysis.tmp","review.tmp"):
            remove(root/name)
    elif renders.is_dir() and not renders.is_symlink():
        for attempt in renders.iterdir():
            if not ATTEMPT.fullmatch(attempt.name):
                continue
            if attempt.name!=state.get("attempt"):
                remove(attempt)
            elif attempt.is_dir() and not attempt.is_symlink():
                manual=attempt/"manual"
                if manual.is_dir() and not manual.is_symlink():
                    for pending in manual.glob("pending-*"):remove(pending)
                    if (manual/"preview/done.json").is_file():
                        remove(attempt/"manual-config.json")
                        remove(manual)
                for scratch in attempt.iterdir():
                    if scratch.name.startswith("hdrer-") and scratch.is_dir():
                        remove(scratch)
    after,_=resources._allocated(root)
    return max(0,before-after) if before is not None and after is not None else None
