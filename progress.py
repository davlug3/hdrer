"""Offline task telemetry; never used to determine rendering success."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import time
from stage_tracker import Tracker

_ranges=[(0.,1.,"")]
_last=None
_last_write=0.
_started=time.monotonic()
_stage_started=_started
_stage_key=None
_history=[]
_highwater=0.
_tracker=Tracker()


def update(stage,done=None,total=None,detail="",fraction=None):
    global _last,_last_write,_stage_started,_stage_key,_highwater
    path=os.environ.get("HDRER_PROGRESS_FILE")
    if not path and os.environ.get("HDRER_VERBOSE")!="1":return
    now=time.monotonic()
    lo,hi,_=_ranges[-1]
    trail=[name for _,_,name in _ranges if name]
    key=tuple(trail+[stage])
    changed=key!=_stage_key
    if changed:
        _stage_key=key
        _stage_started=now
        _history.append(" / ".join(key))
        del _history[:-8]
    measurable=total is not None and total>0 and done is not None
    fraction=max(0.,min(1.,float(fraction))) if fraction is not None else (max(0.,min(1.,done/total)) if measurable else 0.)
    _highwater=max(_highwater,min(.99,lo+(hi-lo)*fraction))
    if not changed and now-_last_write<.7 and not (measurable and done>=total):return
    elapsed=now-_stage_started
    eta=(elapsed*(total-done)/done if measurable and 0<done<total and elapsed>=2 else None)
    event={"stage":stage,"path":trail,"detail":str(detail),"done":int(done) if measurable else None,
           "total":int(total) if measurable else None,"overall":round(_highwater*100,1),
           "elapsed_seconds":round(now-_started,1),"stage_elapsed_seconds":round(elapsed,1),
           "stage_eta_seconds":round(eta,1) if eta is not None else None,
           "updated_at":time.time(),"history":list(_history)}
    import performance
    event["performance"]=performance.snapshot()
    event["pipeline"]=_tracker.describe(trail,stage)
    if path:
        target=Path(path)
        tmp=target.with_suffix(".tmp")
        try:
            tmp.write_text(json.dumps(event,allow_nan=False))
            os.replace(tmp,target)
        except OSError:
            # Telemetry must not abort a valid render.
            pass
    _last=event;_last_write=now
    units=f" [{done}/{total}]" if measurable else ""
    pipeline=event["pipeline"]
    marker=f"Stage {pipeline['current']}/{pipeline['total']} | " if pipeline["current"] else ""
    if pipeline["current_step"]:marker+=f"Step {pipeline['current_step']}/{len(pipeline['steps'])} | "
    print(f"{event['overall']:5.1f}% | {marker}{' / '.join(key)}{units} | {detail}",flush=True)


@contextmanager
def scope(name,start,end,detail=""):
    """Map nested work to a portion of its parent's estimated progress."""
    lo,hi,_=_ranges[-1]
    _ranges.append((lo+(hi-lo)*start,lo+(hi-lo)*end,name))
    try:
        update("Starting",detail=detail)
        yield
        update("Completed",1,1,detail)
    finally:
        _ranges.pop()


def restart(detail):
    """Begin a recovery pass; preserve elapsed time but reset the progress scale."""
    global _highwater,_stage_key
    _highwater=0.
    _stage_key=None
    _tracker.restart()
    phase("Retry processing",0,1,detail)


def phase(name,start,end,detail=""):
    """Set a top-level phase for sequential worker code."""
    _ranges[:]=[(0.,1.,""),(start,end,name)]
    update("Starting",detail=detail)


def segment(name,start,end,detail=""):
    """Set a subphase within the current top-level phase."""
    _ranges[2:]=[]
    lo,hi,_=_ranges[-1]
    _ranges.append((lo+(hi-lo)*start,lo+(hi-lo)*end,name))
    update("Starting",detail=detail)


def step(name,start,end,detail=""):
    """Set a substep within the current segment, e.g. one frame."""
    _ranges[3:]=[]
    lo,hi,_=_ranges[-1]
    _ranges.append((lo+(hi-lo)*start,lo+(hi-lo)*end,name))
    update("Starting",detail=detail)
