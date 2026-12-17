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
lib.hdrer_rotation_estimate_focal.argtypes=[C.POINTER(Ref),C.c_size_t,C.POINTER(C.c_double),C.POINTER(C.c_double)]
ratio=C.c_double();residual=C.c_double()
assert lib.hdrer_rotation_estimate_focal(refs,2,C.byref(ratio),C.byref(residual))==0
assert abs(ratio.value-f/w)<.15,ratio.value
cams=(Camera*2)();loop=C.c_double()
assert lib.hdrer_rotation_solve(refs,(C.c_double*2)(f,f),2,cams,C.byref(loop))==0
np.testing.assert_allclose(np.array(cams[1].rotation).reshape(3,3),R,atol=.025)
lib.hdrer_rotation_estimate_radial.argtypes=[C.POINTER(Ref),C.POINTER(Camera),C.c_size_t,C.POINTER(C.c_double)]
radial=C.c_double()
assert lib.hdrer_rotation_estimate_radial(refs,cams,2,C.byref(radial))==0
assert abs(radial.value)<=.02,radial.value
for projection in [0,1]:
    canvas=Canvas()
    assert lib.hdrer_rotation_bounds(cams,2,projection,f,200000000,C.byref(canvas))==0
    assert canvas.width>500 and canvas.height>300
    assert lib.hdrer_rotation_bounds(cams,2,projection,f,100,C.byref(canvas))!=0
# Different focal lengths and optical centers for each camera.
lib.hdrer_rotation_solve_calibrated.argtypes=[C.POINTER(Ref),C.POINTER(Camera),C.c_size_t,C.POINTER(Camera),C.POINTER(C.c_double)]
ka=np.array([[560.,0,302.],[0,525.,251.],[0,0,1.]])
kb=np.array([[535.,0,335.],[0,580.,224.],[0,0,1.]])
bc=cv.warpPerspective(a,kb@R.T@np.linalg.inv(ka),(w,h))
cr=(Ref*2)(*[Ref(x.ctypes.data_as(C.POINTER(C.c_uint8)),w,h,x.strides[0]) for x in [a,bc]])
ks=(Camera*2)()
for i,k in enumerate([ka,kb]):
    ks[i].width=w;ks[i].height=h
    ks[i].fx=k[0,0];ks[i].fy=k[1,1];ks[i].cx=k[0,2];ks[i].cy=k[1,2]
assert lib.hdrer_rotation_solve_calibrated(cr,ks,2,cams,C.byref(loop))==0
np.testing.assert_allclose(np.array(cams[1].rotation).reshape(3,3),R,atol=.025)
for i in range(2):
    assert (cams[i].fx,cams[i].fy,cams[i].cx,cams[i].cy)==(ks[i].fx,ks[i].fy,ks[i].cx,ks[i].cy)
class Distortion(C.Structure):
    _fields_=[(x,C.c_double) for x in ("k1","k2","p1","p2","k3")]
lib.hdrer_rotation_solve_distorted.argtypes=[C.POINTER(Ref),C.POINTER(Camera),C.POINTER(Distortion),C.c_size_t,C.POINTER(Camera),C.POINTER(C.c_double)]
d=np.array([-.12,.025,.002,-.003,0.])
yy,xx=np.indices((h,w),dtype=np.float32)
def distort(im,k):
    coords=np.stack([xx,yy],axis=-1).reshape(-1,1,2)
    uv=cv.undistortPoints(coords,k,d,P=k).reshape(h,w,2)
    return cv.remap(im,uv[:,:,0],uv[:,:,1],cv.INTER_LINEAR)
ad,bd=distort(a,ka),distort(bc,kb)
dr=(Ref*2)(*[Ref(x.ctypes.data_as(C.POINTER(C.c_uint8)),w,h,x.strides[0]) for x in [ad,bd]])
ds=(Distortion*2)(Distortion(*d),Distortion(*d))
assert lib.hdrer_rotation_solve_distorted(dr,ks,ds,2,cams,C.byref(loop))==0
np.testing.assert_allclose(np.array(cams[1].rotation).reshape(3,3),R,atol=.025)
print("Distortion-aware camera solve passed")
ks[0].fx=0
assert lib.hdrer_rotation_solve_calibrated(cr,ks,2,cams,C.byref(loop))!=0
print("Independent calibrated intrinsics passed")
blank=np.zeros_like(a);refs[1]=Ref(blank.ctypes.data_as(C.POINTER(C.c_uint8)),w,h,blank.strides[0])
assert lib.hdrer_rotation_solve(refs,(C.c_double*2)(f,f),2,cams,C.byref(loop))!=0
assert lib.hdrer_rotation_estimate_focal(refs,2,C.byref(ratio),C.byref(residual))!=0
print("Rotational solve and partial canvas checks passed")

# End-to-end staged rotational project with real encoded synthetic brackets.
import tempfile,struct,zlib
from pathlib import Path
from photo_parity import exif
callback=C.CFUNCTYPE(C.c_int,C.c_void_p,C.c_uint32,C.c_uint32)
@callback
def progress(_,done,total):return 0
@callback
def cancel(_,done,total):return 1
lib.hdrer_project_create_rotational.argtypes=[C.c_char_p,C.POINTER(C.c_char_p),C.c_size_t,C.POINTER(C.c_uint32),C.c_size_t,C.c_int,C.c_int,C.c_double]
lib.hdrer_project_run.argtypes=[C.c_char_p,C.c_uint32,callback,C.c_void_p]
lib.hdrer_project_reset.argtypes=[C.c_char_p,C.c_uint32]
with tempfile.TemporaryDirectory() as tmp:
    parent=Path(tmp);paths=[]
    for view in [a,b]:
        for image,den in [(view//2,125),(view,62)]:
            ok,png=cv.imencode(".png",image);assert ok
            tiff=exif("<",den);chunk=b"eXIf"+tiff
            data=png.tobytes()[:33]+struct.pack(">I",len(tiff))+chunk+struct.pack(">I",zlib.crc32(chunk))+png.tobytes()[33:]
            p=parent/f"{len(paths)}.png";p.write_bytes(data);paths.append(str(p).encode())
    # Calibrated project exercises the distorted solver, bounds, seams and HDR export.
    distorted_paths=[]
    for view in [ad,bd]:
        for image,den in [(view//2,125),(view,62)]:
            ok,png=cv.imencode(".png",image);assert ok
            chunk=b"eXIf"+exif("<",den)
            p=parent/f"distorted-{len(distorted_paths)}.png"
            p.write_bytes(png.tobytes()[:33]+struct.pack(">I",len(chunk)-4)+chunk+struct.pack(">I",zlib.crc32(chunk))+png.tobytes()[33:])
            distorted_paths.append(str(p).encode())
    ks[0].fx=ka[0,0]
    lib.hdrer_project_create_calibrated.argtypes=[C.c_char_p,C.POINTER(C.c_char_p),C.c_size_t,C.POINTER(C.c_uint32),C.c_size_t,C.c_int,C.c_int,C.POINTER(Camera),C.POINTER(Distortion)]
    root=parent/"calibrated";r=str(root).encode()
    assert lib.hdrer_project_create_calibrated(r,(C.c_char_p*4)(*distorted_paths),4,(C.c_uint32*2)(2,2),2,1,0,ks,ds)==0
    assert (root/"project.txt").read_text().startswith("HDRER5 ")
    (root/"quality.v1").write_text("1 0 1")
    for stage in range(5):
        assert lib.hdrer_project_run(r,stage,progress,None)==0,("calibrated",stage)
    assert (root/"master/panorama.hdr").stat().st_size>0
    assert (root/"merge/level.txt").is_file()
    assert (root/"merge/mesh.txt").is_file()
    print("Calibrated distorted HDR project passed")
    array=(C.c_char_p*4)(*paths);groups=(C.c_uint32*2)(2,2)
    for projection in [0,1]:
        root=parent/f"project-{projection}";r=str(root).encode()
        assert lib.hdrer_project_create_rotational(r,array,4,groups,2,1,projection,f/w)==0
        assert (root/"project.txt").read_text().startswith("HDRER4 ")
        for stage in range(5):
            assert lib.hdrer_project_run(r,stage,progress,None)==0,stage
        assert (root/"merge/geometry.txt").read_text().startswith(f"HDRER_ROTATION {projection} ")
        assert (root/"master/panorama.hdr").stat().st_size>0
        sw,sh,_=(root/"merge/seam.txt").read_text().split(); labels=np.fromfile(root/"merge/seam.u8",np.uint8)
        assert len(labels)==int(sw)*int(sh) and labels.max()<=2 and labels.any()
        assert int((root/"merge/multiband.txt").read_text().split()[-3])>0
        assert (root/"input/0").read_bytes()==Path(paths[0].decode()).read_bytes()
        assert lib.hdrer_project_reset(r,2)==0
        assert lib.hdrer_project_run(r,2,cancel,None)!=0
        assert not (root/"pending-merge").exists()
print("Rotational project stage, export and cancellation checks passed")

# Explicit camera ring: verifies periodic longitude bounds independently
# of feature matching, and rejects an oversized output budget.
ring=(Camera*8)()
for i in range(8):
    theta=2*np.pi*i/8
    rot=np.array([[np.cos(theta),0,np.sin(theta)],[0,1,0],[-np.sin(theta),0,np.cos(theta)]])
    ring[i]=Camera(w,h,400,400,(w-1)/2,(h-1)/2,(C.c_double*9)(*rot.ravel()))
for projection in (0,1):
    canvas=Canvas()
    assert lib.hdrer_rotation_bounds(ring,8,projection,400,200000000,C.byref(canvas))==0
    assert abs(canvas.width/canvas.scale-2*np.pi)<1e-9
    assert abs(canvas.theta0+np.pi)<1e-9
    assert lib.hdrer_rotation_bounds(ring,8,projection,400,100,C.byref(canvas))!=0
print("Periodic horizontal ring bounds passed")

# Multi-row synthetic capture with yaw and pitch, unordered references.
pitch=.12
P=np.array([[1,0,0],[0,np.cos(pitch),-np.sin(pitch)],[0,np.sin(pitch),np.cos(pitch)]])
poses=[np.eye(3),R@P,P,R]
images=[cv.warpPerspective(a,K@pose.T@np.linalg.inv(K),(w,h)) for pose in poses]
refs4=(Ref*4)(*[Ref(x.ctypes.data_as(C.POINTER(C.c_uint8)),w,h,x.strides[0]) for x in images])
cams4=(Camera*4)()
assert lib.hdrer_rotation_solve(refs4,(C.c_double*4)(f,f,f,f),4,cams4,C.byref(loop))==0
for cam,pose in zip(cams4,poses):
    np.testing.assert_allclose(np.array(cam.rotation).reshape(3,3),pose,atol=.03)
canvas=Canvas()
assert lib.hdrer_rotation_bounds(cams4,4,0,f,200000000,C.byref(canvas))==0
print("Multi-row fixed-intrinsics rotational bundle refinement passed")

# Joint shared-focal refinement; fixed API must preserve supplied intrinsics.
lib.hdrer_rotation_solve_refined.argtypes=lib.hdrer_rotation_solve.argtypes
initial=f*1.015
refined=(Camera*4)()
assert lib.hdrer_rotation_solve_refined(refs4,(C.c_double*4)(*[initial]*4),4,refined,C.byref(loop))==0
assert abs(refined[0].fx-f)<abs(initial-f),refined[0].fx
for cam in cams4:
    assert cam.fx==f
for cam in refined:
    assert abs(cam.fx-refined[0].fx)<1e-8
print("Joint focal/rotation refinement and manual-intrinsics preservation passed")
