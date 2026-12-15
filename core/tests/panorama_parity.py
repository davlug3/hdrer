"""Synthetic native panorama geometry and scene-linear strip tests."""
import ctypes as C
from pathlib import Path
import sys
import cv2 as cv
import numpy as np

sys.path.insert(0,str(Path(__file__).resolve().parent))
from parity import U8,F32,ptr

D=C.POINTER(C.c_double)

class Reference(C.Structure):
    _fields_=[("bgr",U8),("width",C.c_uint32),("height",C.c_uint32),("stride",C.c_size_t)]

class Geometry(C.Structure):
    _fields_=[("width",C.c_uint32),("height",C.c_uint32),("anchor",C.c_uint32),
              ("verified_edges",C.c_uint32),("max_loop_error_px",C.c_double)]

class View(C.Structure):
    _fields_=[("bgr",F32),("mask",U8),("width",C.c_uint32),("height",C.c_uint32),
              ("bgr_stride",C.c_size_t),("mask_stride",C.c_size_t),("transform",C.c_double*9)]

def run(path):
    lib=C.CDLL(str(Path(path).resolve()))
    solve=lib.hdrer_panorama_solve
    solve.argtypes=[C.POINTER(Reference),C.c_size_t,C.c_uint64,D,C.POINTER(Geometry)]
    solve.restype=C.c_int
    blend=lib.hdrer_panorama_blend_rows
    blend.argtypes=[C.POINTER(View),C.c_size_t,C.c_uint32,C.c_uint32,C.c_uint32,C.c_uint32,F32,U8]
    blend.restype=C.c_int
    rng=np.random.default_rng(700)
    h,w=360,480
    scene=rng.integers(0,256,(h,900,3),np.uint8)
    scene=cv.GaussianBlur(scene,(3,3),.55)
    # Deliberately unordered, with all pairs sharing real overlapping content.
    offsets=[400,0,200]
    images=[np.ascontiguousarray(scene[:,x:x+w]) for x in offsets]
    refs=(Reference*3)(*(Reference(ptr(im,U8),w,h,im.strides[0]) for im in images))
    matrices=np.zeros((3,3,3),np.float64)
    g=Geometry()
    assert solve(refs,3,1000000,ptr(matrices,D),C.byref(g))==0
    assert 870<=g.width<=910 and 355<=g.height<=370,(g.width,g.height)
    assert 0<=g.anchor<3 and g.verified_edges>=2 and g.max_loop_error_px<=9.6
    probes=np.float64([[[80,80],[240,180],[390,270]]])
    for i in range(3):
        for j in range(3):
            relative=np.linalg.inv(matrices[i])@matrices[j]
            expected=probes+np.array([offsets[j]-offsets[i],0])
            np.testing.assert_allclose(cv.perspectiveTransform(probes,relative),expected,atol=3)
    assert solve(refs,3,10000,ptr(matrices,D),C.byref(g))!=0
    blank=np.zeros_like(images[0])
    disconnected=(Reference*2)(refs[0],Reference(ptr(blank,U8),w,h,w*3))
    assert solve(disconnected,2,1000000,ptr(matrices,D),C.byref(g))!=0

    # Known geometry and common radiance: overlap must not modify color,
    # even next to internal validity holes. Invalid output stays black.
    h,w=29,48
    canvas_w=82
    image=np.empty((h,w,3),np.float32);image[:]=[.2,1.25,8.5]
    a=image.copy();b=image.copy()
    ma=np.ones((h,w),np.uint8);mb=ma.copy()
    ma[8:18,38:]=0;mb[0:4,:]=0;ma[0:4,:]=0
    a[ma==0]=0;b[mb==0]=0
    def view(im,mask,dx):
        H=(C.c_double*9)(1,0,dx,0,1,0,0,0,1)
        return View(ptr(im,F32),ptr(mask,U8),w,h,w*3,w,H)
    views=(View*2)(view(a,ma,0),view(b,mb,34))
    out=np.zeros((h,canvas_w,3),np.float32);mask=np.zeros((h,canvas_w),np.uint8)
    for first in range(0,h,7):
        rows=min(7,h-first)
        assert blend(views,2,canvas_w,h,first,rows,ptr(out[first:],F32),ptr(mask[first:],U8))==0
    expected=np.zeros((h,canvas_w),bool);expected[:,:w]|=ma.astype(bool);expected[:,34:]|=mb.astype(bool)
    np.testing.assert_array_equal(mask,expected)
    np.testing.assert_allclose(out[expected],np.broadcast_to(image[0,0],out[expected].shape),atol=1e-6)
    assert not out[~expected].any()
    full=np.empty_like(out);full_mask=np.empty_like(mask)
    assert blend(views,2,canvas_w,h,0,h,ptr(full,F32),ptr(full_mask,U8))==0
    np.testing.assert_array_equal(full,out)
    np.testing.assert_array_equal(full_mask,mask)
    # Fractional inverse sampling must ignore black masked neighbors.
    half=(View*1)(view(a,ma,.5))
    assert blend(half,1,canvas_w,h,0,h,ptr(full,F32),ptr(full_mask,U8))==0
    np.testing.assert_allclose(full[full_mask!=0],np.broadcast_to(image[0,0],full[full_mask!=0].shape),atol=1e-6)
    # Two conflicting samples must select a source instead of averaging ghosts.
    bright=np.ascontiguousarray(b*10)
    conflicting=(View*2)(view(a,ma,0),view(bright,mb,0))
    assert blend(conflicting,2,canvas_w,h,0,h,ptr(full,F32),ptr(full_mask,U8))==0
    both=(ma!=0)&(mb!=0)
    np.testing.assert_allclose(full[:,:w][both],a[both],atol=1e-6)
    print("Native panorama: unordered overlap graph, limits, disconnect rejection, masked feather and strip invariance passed")

if __name__=="__main__":run(sys.argv[1])
