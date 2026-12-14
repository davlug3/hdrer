"""Local Studio resource readings. No psutil, root, or network required."""
import os
from pathlib import Path
import shutil
import time


def _proc(pid):
    try:
        # The comm field can contain spaces and parentheses.
        fields=Path(f"/proc/{pid}/stat").read_text().rsplit(")",1)[1].split()
        ticks=int(fields[11])+int(fields[12])
        rss=max(0,int(fields[21]))*os.sysconf("SC_PAGE_SIZE")
        return ticks,rss,int(fields[19])
    except (OSError,ValueError,IndexError,AttributeError):
        return None


def _mem():
    try:
        values={}
        for line in Path("/proc/meminfo").read_text().splitlines():
            key,_,value=line.partition(":")
            if key in ("MemTotal","MemAvailable"):
                values[key]=int(value.split()[0])*1024
        total,available=values["MemTotal"],values["MemAvailable"]
        return total,max(0,min(total,available))
    except (OSError,ValueError,IndexError,KeyError):
        return None,None


def _cores():
    try:
        return len(os.sched_getaffinity(0)) or 1
    except (OSError,AttributeError):
        return os.cpu_count() or 1


def _allocated(root):
    """Allocated bytes for visible project files; ignore sparse holes and symlinks."""
    allocated=temporary=0
    seen=set()
    errors=False
    def failed(_):
        nonlocal errors
        errors=True
    for directory,dirs,files in os.walk(root,onerror=failed,followlinks=False):
        rel=Path(directory).relative_to(root)
        scratch=any(part.startswith(("hdrer-","angle-")) for part in rel.parts)
        for name in files:
            try:
                p=Path(directory)/name
                if p.is_symlink():continue
                st=p.stat()
                identity=(st.st_dev,st.st_ino)
                if identity in seen:continue
                seen.add(identity)
                size=st.st_blocks*512 if hasattr(st,"st_blocks") else st.st_size
                allocated+=size
                if scratch:temporary+=size
            except FileNotFoundError:
                # Worker may clean its temporary files during the scan.
                continue
            except OSError:
                errors=True
    return (None,None) if errors else (allocated,temporary)


class Monitor:
    def __init__(self):
        self.previous={}
        self.storage={}
        self.peak={}

    def sample(self,root,worker_pid=None):
        now=time.monotonic()
        root=Path(root)
        pids=[os.getpid()]
        if worker_pid and worker_pid!=pids[0]:pids.append(worker_pid)
        readings=[_proc(pid) for pid in pids]
        rss=cpu=None
        key=(str(root),worker_pid)
        if all(r is not None for r in readings):
            rss=sum(r[1] for r in readings)
            identity=tuple((pid,r[2]) for pid,r in zip(pids,readings))
            ticks=sum(r[0] for r in readings)
            old=self.previous.get(key)
            if old and identity==old[0] and now>old[1] and ticks>=old[2]:
                try:
                    cpu=round((ticks-old[2])/os.sysconf("SC_CLK_TCK")/(now-old[1])*100/_cores(),1)
                except (ValueError,OSError,AttributeError,ZeroDivisionError):
                    pass
                if cpu is not None:cpu=max(0.,min(100.,cpu))
            self.previous[key]=(identity,now,ticks)
            self.peak[key]=max(rss,self.peak.get(key,0))
        else:
            self.previous.pop(key,None)
        # One current task per project: keep only the current process identity.
        for oldkey in list(self.previous):
            if oldkey[0]==key[0] and oldkey!=key:self.previous.pop(oldkey,None)
        for oldkey in list(self.peak):
            if oldkey[0]==key[0] and oldkey!=key:self.peak.pop(oldkey,None)
        total,available=_mem()
        cached=self.storage.get(root)
        if not cached or now-cached[0]>=5:
            try:
                project,scratch=_allocated(root)
            except OSError:
                project=scratch=None
            cached=(now,project,scratch)
            self.storage[root]=cached
        try:
            disk=shutil.disk_usage(root)
            disk_total,disk_free=disk.total,disk.free
        except OSError:
            disk_total=disk_free=None
        return {"rss_bytes":rss,"peak_rss_bytes":self.peak.get(key) if rss is not None else None,
                "cpu_percent":cpu,"cpu_cores":_cores(),"ram_total_bytes":total,"ram_available_bytes":available,
                "project_bytes":cached[1],"scratch_bytes":cached[2],
                "disk_total_bytes":disk_total,"disk_free_bytes":disk_free,
                "storage_age_seconds":round(now-cached[0],1),"worker_active":bool(worker_pid)}
