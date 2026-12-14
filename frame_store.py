"""Bound bracket RAM independently of output dimensions.

Original resolution is retained; only alignment/statistics proxies are reduced.
Memory estimates are conservative planning hints, not an Android RAM guarantee.
"""
from pathlib import Path
import shutil
import os
import numpy as np
import progress
import cv2 as cv

MiB=1024**2


def memory_budget():
    available=512*MiB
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
            available=min(available,max(0,int(Path(limit).read_text())-int(Path(current).read_text())))
        except (OSError,ValueError):pass
    return max(16*MiB,min(512*MiB,int(available*.35)))


def strip_rows(width,bytes_per_pixel=160,budget=None,maximum=128):
    return max(1,min(maximum,(memory_budget() if budget is None else budget)//max(1,width*bytes_per_pixel*4)))


def tile_size(budget=None):
    b=memory_budget() if budget is None else budget
    return 128 if b<64*MiB else 256 if b<192*MiB else 512


def require_disk(root,nbytes):
    free=shutil.disk_usage(root).free
    required=nbytes+64*MiB
    if free<required:
        raise ValueError(f'Insufficient temporary storage: {free/MiB:.0f} MiB free, '
                         f'{required/MiB:.0f} MiB required ({nbytes/MiB:.0f} MiB allocation + 64 MiB reserve); '
                         f'free at least {(required-free)/MiB:.0f} MiB more')


class Store:
    def __init__(self,root,budget=None):
        self.root=Path(root)
        self.root.mkdir(parents=True,exist_ok=True)
        self.budget=memory_budget() if budget is None else int(budget)
        self.serial=0
        self.bytes_written=0

    def array(self,shape,dtype):
        nbytes=int(np.prod(shape,dtype=np.int64))*np.dtype(dtype).itemsize
        require_disk(self.root,nbytes)
        self.serial+=1
        path=self.root/f"frame-{self.serial:06d}.npy"
        out=np.lib.format.open_memmap(path,mode="w+",dtype=dtype,shape=shape)
        self.bytes_written+=nbytes
        return out

    def put(self,im):
        out=self.array(im.shape,im.dtype)
        for y in range(0,im.shape[0],128):out[y:y+128]=im[y:y+128]
        out.flush()
        return out

    def load(self,paths,reader):
        frames=[]
        for i,path in enumerate(paths):
            progress.update('Decode and spool source',i,len(paths),f'Frame {i+1} of {len(paths)}')
            im=reader(path)
            frames.append(self.put(im))
            del im
        return frames

    def mask(self,shape):
        out=self.array(shape,np.bool_)
        out[:]=True
        return out

    def warp(self,source,target,H):
        """Strip-wise global warp with interpolation-safe source validity."""
        h,w=target.shape[:2]
        if max(*source.shape[:2],h,w)>=32767:
            raise ValueError("Source dimensions exceed OpenCV warp limits")
        out=self.array((h,w,3),source.dtype)
        mask=self.array((h,w),np.bool_)
        # Erosion equivalent to registration.warp, using a halo per strip.
        source_mask=self.array(source.shape[:2],np.uint8)
        source_mask[:]=255
        rows=strip_rows(w,32,self.budget)
        for y in range(0,h,rows):
            end=min(h,y+rows)
            progress.update('Warp full-resolution frame',y,h,'Image rows')
            top,bottom=max(0,y-1),min(h,end+1)
            shift=np.array([[1.,0.,0.],[0.,1.,-top],[0.,0.,1.]])
            T=shift@H
            color=cv.warpPerspective(source,T,(w,bottom-top),flags=cv.INTER_LINEAR)
            valid=cv.warpPerspective(source_mask,T,(w,bottom-top),flags=cv.INTER_NEAREST)
            valid=cv.erode(valid,np.ones((3,3),np.uint8),borderType=cv.BORDER_CONSTANT,borderValue=0)>0
            core=slice(y-top,end-top)
            out[y:end]=color[core]
            mask[y:end]=valid[core]
        out.flush();mask.flush()
        if mask.mean()<.65:raise ValueError("Insufficient common valid area for stack")
        return out,mask

    def refine(self,source,target,valid,payload=None):
        import meshwarp
        return meshwarp.best(source,target,valid,payload=payload,store=self)

    def prune(self,keep):
        """Remove only scratch arrays no longer needed by the caller.

        Callers must drop references to discarded memmaps before pruning so
        their disk blocks can actually be reclaimed.
        """
        paths={Path(a.filename).resolve() for a in keep if isinstance(a,np.memmap)
               and getattr(a,"filename",None)}
        reclaimed=0
        for path in self.root.glob("frame-*.npy"):
            if path.resolve() in paths:continue
            try:
                size=path.stat().st_size
                path.unlink()
                reclaimed+=size
            except (FileNotFoundError,PermissionError):
                continue
        return reclaimed

    def report(self):
        return {"storage":"disk-backed-frames","memory_budget_mib":round(self.budget/MiB,1),
                "temporary_arrays_mib":round(self.bytes_written/MiB,1),
                "resolution_policy":"native-resolution; no implicit downsampling"}
