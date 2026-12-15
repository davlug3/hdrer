"""Run with the desktop shared library path. No runtime integration required."""
import ctypes as C
from pathlib import Path
import sys

import numpy as np
sys.path.insert(0,str(Path(__file__).resolve().parents[2]))
import radiance
import display_tone

U8=C.POINTER(C.c_uint8)
F32=C.POINTER(C.c_float)
U16=C.POINTER(C.c_uint16)

class Frame(C.Structure):
    _fields_=[("bgr",U8),("mask",U8),("bgr_stride",C.c_size_t),
              ("mask_stride",C.c_size_t),("seconds",C.c_float)]

class Stats(C.Structure):
    _fields_=[(name,C.c_uint64) for name in
              ("covered_pixels","motion_pixels","missing_channels","no_coherent_pixels")]

def ptr(a,t):return a.ctypes.data_as(t)

def run(path):
    lib=C.CDLL(str(Path(path).resolve()))
    lib.hdrer_core_abi_version.restype=C.c_uint32
    assert lib.hdrer_core_abi_version()==1
    merge=lib.hdrer_merge_rows
    merge.argtypes=[C.POINTER(Frame),C.c_size_t,C.c_uint32,C.c_uint32,
                    C.c_uint32,C.c_uint32,F32,C.c_size_t,C.c_float,F32,U8,C.POINTER(Stats)]
    merge.restype=C.c_int
    tone=lib.hdrer_tone_u16
    tone.argtypes=[F32,U8,C.c_size_t,C.c_float,C.c_float,U16]
    tone.restype=C.c_int
    rng=np.random.default_rng(2718)
    h,w=43,61
    times=np.array([.25,.5,1.],np.float32)
    # Distinct response per channel; expose clipped and moving regions.
    lut=np.maximum(np.arange(256,dtype=np.float32)/255,1e-6)[:,None]**np.array([1.,1.1,.9],np.float32)
    lut=np.ascontiguousarray(lut,np.float32)
    scene=rng.uniform(.04,1.8,(h,w,3)).astype(np.float32)
    frames=[np.ascontiguousarray(np.round(np.clip((scene*t)**(1/np.array([1.,1.1,.9])),0,1)*255).astype(np.uint8)) for t in times]
    frames[2][10:18,20:29]=100
    for a in frames:a[2:5,2:5]=[255,0,190]
    masks=[np.ones((h,w),np.uint8) for _ in times]
    masks[0][:4,:]=0
    masks[1][:,:5]=0
    for mask in masks:mask[-3:,-4:]=0
    aligned=[(i,a,m.astype(bool),{}) for i,(a,m) in enumerate(zip(frames,masks))]
    native=(Frame*len(frames))(*(Frame(ptr(a,U8),ptr(m,U8),a.strides[0],m.strides[0],t)
                                 for a,m,t in zip(frames,masks,times)))
    for ref in range(len(frames)):
        expected,valid,report=radiance.merge(aligned,times,lut[:,None,:],ref,strip=7)
        out=np.zeros_like(expected);coverage=np.zeros((h,w),np.uint8)
        totals=np.zeros(4,np.int64)
        for first in range(0,h,5):
            rows=min(5,h-first);stats=Stats()
            status=merge(native,len(native),w,h,first,rows,ptr(lut,F32),ref,.4,
                         ptr(out[first:first+rows],F32),ptr(coverage[first:first+rows],U8),C.byref(stats))
            assert status==0,status
            totals+=np.array([getattr(stats,k) for k,_ in Stats._fields_])
        np.testing.assert_array_equal(coverage,valid)
        np.testing.assert_allclose(out,expected,rtol=3e-6,atol=3e-7)
        np.testing.assert_array_equal(totals,[round(report["coverage_fraction"]*h*w),
            round(report["motion_fraction"]*h*w),round(report["unrecoverable_channel_fraction"]*h*w*3),
            round(report["no_unclipped_rgb_fraction"]*h*w)])
        key=display_tone.exposure_key(expected,valid)
        for ev in (-2.,0.,2.):
            encoded=np.empty_like(out,dtype=np.uint16)
            assert tone(ptr(out,F32),ptr(coverage,U8),h*w,key,ev,ptr(encoded,U16))==0
            baseline=display_tone.encode(expected,key,ev);baseline[~valid]=0
            np.testing.assert_allclose(encoded.astype(np.int32),baseline.astype(np.int32),rtol=0,atol=2)
    print("Native/Python parity passed: 3 references, motion halo, masks, clipping, 3 display exposures")

if __name__=="__main__":run(sys.argv[1])
