import ctypes as C
import sys
import numpy as np
import cv2 as cv
class Ref(C.Structure):
    _fields_=[("bgr",C.POINTER(C.c_uint8)),("width",C.c_uint32),("height",C.c_uint32),("stride",C.c_size_t)]
class Camera(C.Structure):
    _fields_=[("width",C.c_uint32),("height",C.c_uint32),("fx",C.c_double),("fy",C.c_double),("cx",C.c_double),("cy",C.c_double),("rotation",C.c_double*9)]
class Canvas(C.Structure):
    _fields_=[("width",C.c_uint32),("height",C.c_uint32),("scale",C.c_double),("theta0",C.c_double),("v0",C.c_double)]
lib=C.CDLL(sys.argv[1])
lib.hdrer_rotation_solve.argtypes=[C.POINTER(Ref),C.POINTER(C.c_double),C.c_size_t,C.POINTER(Camera),C.POINTER(C.c_double)]
lib.hdrer_rotation_bounds.argtypes=[C.POINTER(Camera),C.c_size_t,C.c_int,C.c_double,C.c_uint64,C.POINTER(Canvas)]
w,h,f=640,480,550.
K=np.array([[f,0,(w-1)/2],[0,f,(h-1)/2],[0,0,1.]])
a=np.random.default_rng(42).integers(0,256,(h,w,3),dtype=np.uint8)
a=cv.GaussianBlur(a,(3,3),.6)
t=.18
R=np.array([[np.cos(t),0,np.sin(t)],[0,1,0],[-np.sin(t),0,np.cos(t)]])
b=cv.warpPerspective(a,K@R.T@np.linalg.inv(K),(w,h))
refs=(Ref*2)(*[Ref(x.ctypes.data_as(C.POINTER(C.c_uint8)),w,h,x.strides[0]) for x in [a,b]])
cams=(Camera*2)();loop=C.c_double()
assert lib.hdrer_rotation_solve(refs,(C.c_double*2)(f,f),2,cams,C.byref(loop))==0
np.testing.assert_allclose(np.array(cams[1].rotation).reshape(3,3),R,atol=.025)
for projection in [0,1]:
    canvas=Canvas()
    assert lib.hdrer_rotation_bounds(cams,2,projection,f,200000000,C.byref(canvas))==0
    assert canvas.width>500 and canvas.height>300
    assert lib.hdrer_rotation_bounds(cams,2,projection,f,100,C.byref(canvas))!=0
blank=np.zeros_like(a);refs[1]=Ref(blank.ctypes.data_as(C.POINTER(C.c_uint8)),w,h,blank.strides[0])
assert lib.hdrer_rotation_solve(refs,(C.c_double*2)(f,f),2,cams,C.byref(loop))!=0
print("Rotational solve and partial canvas checks passed")
