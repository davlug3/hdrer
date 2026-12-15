"""Run with the desktop shared library path. No runtime integration required."""
import ctypes as C
from pathlib import Path
import sys

import numpy as np
sys.path.insert(0,str(Path(__file__).resolve().parents[2]))
import radiance
import display_tone
import diagnostics
import rgbe
import tempfile
import io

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
    codec_parity(lib)
    print("Native/Python parity passed: 3 references, motion halo, masks, clipping, 3 display exposures")

def codec_parity(lib):
    read_fn=C.CFUNCTYPE(C.c_size_t,C.c_void_p,U8,C.c_size_t)
    write_fn=C.CFUNCTYPE(C.c_size_t,C.c_void_p,U8,C.c_size_t)
    handle=C.c_void_p
    lib.hdrer_rgbe_reader_open.argtypes=[read_fn,C.c_void_p,C.POINTER(handle),C.POINTER(C.c_uint32),C.POINTER(C.c_uint32)]
    lib.hdrer_rgbe_writer_open.argtypes=[write_fn,C.c_void_p,C.c_uint32,C.c_uint32,C.POINTER(handle)]
    for name in ("hdrer_rgbe_read_row","hdrer_rgbe_write_row"):
        getattr(lib,name).argtypes=[handle,F32,C.c_size_t]
    for name in ("hdrer_rgbe_reader_close","hdrer_rgbe_writer_close"):
        getattr(lib,name).argtypes=[handle]
        getattr(lib,name).restype=None
    lib.hdrer_rgbe_writer_finish.argtypes=[handle]
    def encode(image):
        stream=io.BytesIO()
        @write_fn
        def write(_,p,n):return stream.write(C.string_at(p,n))
        h,w=image.shape[:2];writer=handle()
        assert lib.hdrer_rgbe_writer_open(write,None,w,h,C.byref(writer))==0
        try:
            assert lib.hdrer_rgbe_writer_finish(writer)!=0
            for row in image:
                assert lib.hdrer_rgbe_write_row(writer,ptr(row,F32),row.size)==0
            assert lib.hdrer_rgbe_writer_finish(writer)==0
        finally:lib.hdrer_rgbe_writer_close(writer)
        return stream.getvalue()
    def decode(data,expect_error=False):
        stream=io.BytesIO(data)
        @read_fn
        def read(_,p,n):
            chunk=stream.read(n)
            C.memmove(p,chunk,len(chunk))
            return len(chunk)
        reader=handle();w=C.c_uint32();h=C.c_uint32()
        status=lib.hdrer_rgbe_reader_open(read,None,C.byref(reader),C.byref(w),C.byref(h))
        if status!=0:
            assert expect_error
            return
        try:
            image=np.empty((h.value,w.value,3),np.float32)
            for row in image:
                if lib.hdrer_rgbe_read_row(reader,ptr(row,F32),row.size)!=0:
                    assert expect_error
                    return
            assert not expect_error
            return image
        finally:lib.hdrer_rgbe_reader_close(reader)
    rng=np.random.default_rng(432)
    with tempfile.TemporaryDirectory() as folder:
        for width in (1,7,8,129,513):
            image=np.ascontiguousarray(rng.random((9,width,3),dtype=np.float32)*100)
            image[0,0]=0
            path=Path(folder)/f"{width}.hdr"
            rgbe.write(path,image)
            data=encode(image)
            assert data==path.read_bytes(),f"RGBE byte parity width {width}"
            np.testing.assert_array_equal(decode(data),rgbe.read(path))
            decode(data[:-1],True)
        decode(b"not hdr",True)
        decode(b"#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y 1 +X 8\n"+bytes([2,2,0,8,0]),True)
        legacy=b"#?RGBE\nFORMAT=32-bit_rle_rgbe\n\n-Y 1 +X 3\n"+bytes([128,64,32,129,1,1,1,2])
        np.testing.assert_array_equal(decode(legacy),np.tile(np.array([.25,.5,1.],np.float32),(1,3,1)))
    lib.hdrer_response_validate.argtypes=[F32,F32]
    lib.hdrer_response_srgb.argtypes=[F32,F32]
    lut=np.repeat(np.maximum(np.arange(256,dtype=np.float32),1)[:,None],3,axis=1)
    lut[20]=lut[19]*.9
    out=np.empty_like(lut)
    assert lib.hdrer_response_validate(ptr(lut,F32),ptr(out,F32))==0
    np.testing.assert_array_equal(out,np.maximum.accumulate(lut,axis=0))
    assert lib.hdrer_response_srgb(ptr(lut,F32),ptr(out,F32))==0
    np.testing.assert_allclose(out,diagnostics.srgb_curve(lut[:,None,:])[:,0,:],rtol=2e-6,atol=1e-7)
    descending=lut[::-1].copy()
    assert lib.hdrer_response_validate(ptr(descending,F32),ptr(out,F32))!=0
    lib.hdrer_exposure_key.argtypes=[F32,U8,C.c_uint32,C.c_uint32,C.c_size_t,C.c_size_t,C.POINTER(C.c_float)]
    image=rng.random((531,719,3),dtype=np.float32)
    mask=(rng.random(image.shape[:2])>.2).astype(np.uint8)
    key=C.c_float()
    assert lib.hdrer_exposure_key(ptr(image,F32),ptr(mask,U8),719,531,719*3,719,C.byref(key))==0
    np.testing.assert_allclose(key.value,display_tone.exposure_key(image,mask.astype(bool)),rtol=1e-6)
    print("RGBE byte parity, legacy decoding, malformed inputs, response LUT and exposure key passed")

if __name__=="__main__":run(sys.argv[1])
