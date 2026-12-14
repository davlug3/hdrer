"""CPU scheduling for one local worker; no root or third-party dependencies."""
from concurrent.futures import ThreadPoolExecutor
from collections import deque
import math
import os
from pathlib import Path

MODES=("adaptive","battery","balanced","high","maximum")
MiB=1024**2
_config=None
_cv=None
_active_workers=0


def cores():
    try:
        return max(1,len(os.sched_getaffinity(0)))
    except (OSError,AttributeError):
        return max(1,os.cpu_count() or 1)


def available_memory():
    available=None
    try:
        for line in Path("/proc/meminfo").read_text().splitlines():
            if line.startswith("MemAvailable:"):
                available=int(line.split()[1])*1024
                break
    except (OSError,ValueError,IndexError):
        pass
    for limit,current in (("/sys/fs/cgroup/memory.max","/sys/fs/cgroup/memory.current"),
                          ("/sys/fs/cgroup/memory/memory.limit_in_bytes","/sys/fs/cgroup/memory/memory.usage_in_bytes")):
        try:
            free=max(0,int(Path(limit).read_text())-int(Path(current).read_text()))
            available=free if available is None else min(available,free)
        except (OSError,ValueError):pass
    return available


def temperature():
    # Read only identified CPU/SoC thermal zones, not battery/skin sensors.
    values=[]
    for zone in Path("/sys/class/thermal").glob("thermal_zone*"):
        try:
            kind=(zone/"type").read_text().strip().lower()
            if not any(k in kind for k in ("cpu","soc","cluster","tsens")):continue
            if any(k in kind for k in ("battery","skin","virtual")):continue
            value=float((zone/"temp").read_text())
            if abs(value)>1000:value/=1000
            if 0<value<130:values.append(value)
        except (OSError,ValueError):
            continue
    return max(values) if values else None


def plan(mode="adaptive",count=None,available=None,temp=None,explicit=None):
    n=max(1,int(cores() if count is None else count))
    if mode not in MODES:raise ValueError("Invalid performance profile")
    if explicit is not None:
        threads=max(1,min(n,int(explicit)))
    elif mode=="battery":threads=min(2,n)
    elif mode=="balanced":threads=max(1,n//2)
    elif mode=="high":threads=max(1,math.ceil(n*.75))
    elif mode=="maximum":threads=n
    else:
        # Conservative initial budget; Android may conceal memory/thermal data.
        threads=max(1,math.ceil(n*.75))
        if available is not None:
            threads=min(threads,max(1,available//(192*MiB)))
        else:
            threads=min(threads,4)
        if temp is not None:
            if temp>=80:threads=min(threads,2)
            elif temp>=70:threads=min(threads,max(1,n//2))
    return {"profile":mode,"threads":threads,"cores":n,
            "temperature_c":round(temp,1) if temp is not None else None,
            "available_memory_bytes":available,"explicit_threads":explicit}


def configure(cv,explicit=None):
    global _config,_cv
    _cv=cv
    mode=os.environ.get("HDRER_PERFORMANCE","adaptive")
    _config=plan(mode,available=available_memory(),temp=temperature(),explicit=explicit)
    cv.setNumThreads(_config["threads"])
    _config["threads"]=max(1,cv.getNumThreads())
    print(f"Performance: {mode}; OpenCV threads {_config['threads']}/{_config['cores']}; "
          f"CPU thermal reading {_config['temperature_c'] if _config['temperature_c'] is not None else 'unavailable'}",flush=True)
    return dict(_config)


def snapshot():
    return {**_config,"parallel_workers":_active_workers} if _config else None


def workers_for(budget,bytes_per_job):
    if not _config:return 1
    threads=_config["threads"]
    available=available_memory()
    if available is not None:
        budget=min(budget,max(0,available//3))
    if _config["profile"]=="adaptive" and _config["explicit_threads"] is None:
        current=plan("adaptive",available=available,temp=temperature())
        threads=min(threads,current["threads"])
    return max(1,min(threads,int(budget)//max(1,int(bytes_per_job))))


def ordered_map(fn,items,workers):
    """Yield results in input order with at most workers jobs outstanding.

    OpenCV's thread setting is process-wide, so set it once outside the pool
    and restore only after all tasks stop. Avoid nested native thread pools.
    """
    global _active_workers
    workers=max(1,int(workers))
    if workers==1 or _cv is None:
        yield from map(fn,items)
        return
    old=_cv.getNumThreads()
    _cv.setNumThreads(1)
    _active_workers=workers
    try:
        iterator=iter(items)
        with ThreadPoolExecutor(max_workers=workers) as executor:
            pending=deque()
            for _ in range(workers):
                try:pending.append(executor.submit(fn,next(iterator)))
                except StopIteration:break
            while pending:
                result=pending.popleft().result()
                yield result
                del result
                try:pending.append(executor.submit(fn,next(iterator)))
                except StopIteration:pass
    finally:
        _active_workers=0
        _cv.setNumThreads(old)
