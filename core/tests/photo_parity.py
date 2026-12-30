"""Exercise optional OpenCV module through its C ABI."""
import ctypes as C
from pathlib import Path
import struct
import sys
import zlib
import tempfile
import cv2 as cv
import numpy as np

sys.path.insert(0,str(Path(__file__).resolve().parent))
from parity import Frame, U8, F32, ptr


class Meta(C.Structure):
    _fields_=[("width",C.c_uint32),("height",C.c_uint32),("orientation",C.c_uint32),
              ("seconds",C.c_double),("f_number",C.c_double),("iso",C.c_double),
              ("present",C.c_uint32),("make",C.c_char*128),("model",C.c_char*128),
              ("lens",C.c_char*128),("focal_mm",C.c_double),
              ("white_balance",C.c_uint32),("color_space",C.c_uint32)]


class Registration(C.Structure):
    _fields_=[("model",C.c_uint32),("inliers",C.c_uint32),
              ("median_error_proxy_px",C.c_float),("feature_coverage",C.c_float)]


def exif(endian="<",shutter_denominator=125):
    # Minimal self-contained TIFF IFD0 and Exif IFD, both byte orders.
    pack=lambda fmt,*v:struct.pack(endian+fmt,*v)
    def entry(tag,typ,count,value):
        return pack("HHI",tag,typ,count)+value.ljust(4,b"\0")
    first_size=2+4*12+4
    child=8+first_size
    data=child+2+3*12+4
    return ((b"II" if endian=="<" else b"MM")+pack("HI",42,8)+pack("H",4)+
            entry(0x010f,2,4,b"Cam\0")+entry(0x0110,2,4,b"Mod\0")+
            entry(0x0112,3,1,pack("H",1))+entry(0x8769,4,1,pack("I",child))+pack("I",0)+
            pack("H",3)+entry(0x829a,5,1,pack("I",data))+
            entry(0x829d,5,1,pack("I",data+8))+entry(0x8827,3,1,pack("H",100))+
            pack("I",0)+pack("IIII",1,shutter_denominator,4,1))


def run(path):
    lib=C.CDLL(str(Path(path).resolve()))
    handle=C.c_void_p
    D=C.POINTER(C.c_double)
    lib.hdrer_photo_metadata.argtypes=[U8,C.c_size_t,C.POINTER(Meta)]
    lib.hdrer_photo_exposure_schedule.argtypes=[C.POINTER(Meta),C.c_size_t,F32]
    lib.hdrer_photo_decode.argtypes=[U8,C.c_size_t,C.POINTER(handle)]
    lib.hdrer_photo_view.argtypes=[handle,C.POINTER(U8),C.POINTER(C.c_uint32),C.POINTER(C.c_uint32),C.POINTER(C.c_size_t)]
    lib.hdrer_photo_close.argtypes=[handle];lib.hdrer_photo_close.restype=None
    lib.hdrer_register_pair.argtypes=[U8,C.c_uint32,C.c_uint32,C.c_size_t,U8,C.c_uint32,C.c_uint32,C.c_size_t,D,C.POINTER(Registration)]
    lib.hdrer_warp_rows.argtypes=[U8,C.c_uint32,C.c_uint32,C.c_size_t,C.c_uint32,C.c_uint32,D,C.c_uint32,C.c_uint32,U8,U8]
    lib.hdrer_calibrate_response.argtypes=[C.POINTER(Frame),C.c_size_t,C.c_uint32,C.c_uint32,F32]
    rng=np.random.default_rng(49)
    h,w=320,480
    target=rng.integers(0,256,(h,w,3),np.uint8)
    ok,png=cv.imencode(".png",target);assert ok
    ok,jpg=cv.imencode(".jpg",target);assert ok
    meta=Meta()
    for endian in ("<",">"):
        tiff=exif(endian)
        payload=b"Exif\0\0"+tiff
        data=np.frombuffer(jpg.tobytes()[:2]+b"\xff\xe1"+struct.pack(">H",len(payload)+2)+payload+jpg.tobytes()[2:],np.uint8)
        assert lib.hdrer_photo_metadata(ptr(data,U8),data.size,C.byref(meta))==0
        assert meta.width==w and meta.height==h and meta.make==b"Cam" and meta.model==b"Mod"
        assert meta.seconds==1/125 and meta.iso==100 and meta.f_number==4 and meta.orientation==1
        assert meta.present&31==31
        # PNG eXIf before the IDAT stream.
        chunk=b"eXIf"+tiff
        data=np.frombuffer(png.tobytes()[:33]+struct.pack(">I",len(tiff))+chunk+struct.pack(">I",zlib.crc32(chunk))+png.tobytes()[33:],np.uint8)
        assert lib.hdrer_photo_metadata(ptr(data,U8),data.size,C.byref(meta))==0
        assert meta.seconds==1/125
    pair=(Meta*2)(meta,meta);pair[1].seconds=1/30
    times=np.zeros(2,np.float32)
    assert lib.hdrer_photo_exposure_schedule(pair,2,ptr(times,F32))==0
    np.testing.assert_allclose(times,[1/125,1/30])
    # Mixed ISO is allowed: schedule returns ISO-normalized exposure
    # (shutter * ISO/100) for scene-linear radiance normalization.
    pair[1].iso=200
    assert lib.hdrer_photo_exposure_schedule(pair,2,ptr(times,F32))==0
    np.testing.assert_allclose(times,[1/125,(1/30)*2])
    invalid=np.frombuffer(b"\xff\xd8\xff\xe1\xff\xffbad",np.uint8)
    assert lib.hdrer_photo_metadata(ptr(invalid,U8),invalid.size,C.byref(meta))!=0
    photo=handle()
    assert lib.hdrer_photo_decode(ptr(png,U8),png.size,C.byref(photo))==0
    try:
        pixels=U8();dw=C.c_uint32();dh=C.c_uint32();stride=C.c_size_t()
        assert lib.hdrer_photo_view(photo,C.byref(pixels),C.byref(dw),C.byref(dh),C.byref(stride))==0
        assert (dw.value,dh.value)==(w,h)
        view=np.ctypeslib.as_array(pixels,shape=(h*stride.value,)).reshape(h,stride.value)[:,:w*3].reshape(h,w,3)
        np.testing.assert_array_equal(view,target)
    finally:lib.hdrer_photo_close(photo)
    source=cv.warpAffine(target,np.float32([[1,0,9],[0,1,-6]]),(w,h))
    transform=np.zeros((3,3),np.float64);info=Registration()
    assert lib.hdrer_register_pair(ptr(source,U8),w,h,w*3,ptr(target,U8),w,h,w*3,ptr(transform,D),C.byref(info))==0
    np.testing.assert_allclose(transform[:2,2],[-9,6],atol=1.5)
    for name in ("hdrer_register_pair_orb","hdrer_register_auto"):
        method=getattr(lib,name)
        method.argtypes=lib.hdrer_register_pair.argtypes
        transform.fill(np.nan)
        assert method(ptr(source,U8),w,h,w*3,ptr(target,U8),w,h,w*3,ptr(transform,D),C.byref(info))==0
        assert np.isfinite(transform).all()
        np.testing.assert_allclose(transform[:2,2],[-9,6],atol=1.5)
    assert info.inliers>=14 and info.feature_coverage>=.06
    # Use an integer transform for exact interpolation/mask parity.
    transform=np.array([[1.,0,-9],[0,1.,6],[0,0,1.]],np.float64)
    warped=np.empty_like(source);mask=np.empty((h,w),np.uint8)
    for first in range(0,h,37):
        rows=min(37,h-first)
        assert lib.hdrer_warp_rows(ptr(source,U8),w,h,w*3,w,h,ptr(transform,D),first,rows,ptr(warped[first:],U8),ptr(mask[first:],U8))==0
    expected=cv.warpPerspective(source,transform,(w,h))
    expected_mask=cv.erode(cv.warpPerspective(np.full((h,w),255,np.uint8),transform,(w,h),flags=cv.INTER_NEAREST),np.ones((3,3),np.uint8),borderType=cv.BORDER_CONSTANT,borderValue=0)
    np.testing.assert_array_equal(warped,expected)
    np.testing.assert_array_equal(mask,expected_mask)
    # Synthetic gamma response with sufficient code range and exposure overlap.
    scene=rng.uniform(.01,2.,(64,64,3)).astype(np.float32)
    exposures=[.125,.25,.5,1.]
    images=[np.round(np.clip(scene*t,0,1)**(1/2.2)*255).astype(np.uint8) for t in exposures]
    valid=np.ones((64,64),np.uint8)
    frames=(Frame*len(images))(*(Frame(ptr(im,U8),ptr(valid,U8),192,64,t) for im,t in zip(images,exposures)))
    curve=np.zeros((256,3),np.float32)
    assert lib.hdrer_calibrate_response(frames,len(frames),64,64,ptr(curve,F32))==0
    assert np.isfinite(curve).all() and np.all(curve>0) and np.all(np.diff(curve,axis=0)>=0)
    mesh_refinement_test(lib)
    handheld_registration_test(lib)
    analysis_test(lib)
    project_test(lib)
    print("Native photo module: EXIF endian parity, metadata gate, decode, translation, strip mask and calibrated LUT passed")



def mesh_refinement_test(lib):
    class MeshField(C.Structure):
        _fields_=[("cols",C.c_uint32),("rows",C.c_uint32),
                  ("scale",C.c_double),("step",C.c_double),
                  ("nodes",C.POINTER(C.c_float))]
    lib.hdrer_mesh_compute.argtypes=[
        U8,C.c_uint32,C.c_uint32,C.c_size_t,
        U8,C.c_uint32,C.c_uint32,C.c_size_t,
        C.c_uint32,C.c_uint32,C.c_double,C.POINTER(MeshField),
        C.POINTER(Registration)]
    rng=np.random.default_rng(731)
    h,w=900,1600
    base=cv.GaussianBlur(rng.integers(0,256,(h,w,3),np.uint8),(3,3),.6)
    source=cv.warpAffine(base,np.float32([[1,0,4],[0,1,-3]]),(w,h))
    step=24.
    scale=min(1.,1400./max(w,h))
    proxy_w=int(round(w*scale));proxy_h=int(round(h*scale))
    cols=int(np.ceil((proxy_w-1)/step))+1
    rows=int(np.ceil((proxy_h-1)/step))+1
    nodes=np.zeros(cols*rows*2,np.float32)
    field=MeshField(cols,rows,0.,step,nodes.ctypes.data_as(C.POINTER(C.c_float)))
    info=Registration()
    # An undersized grid must fail instead of silently leaving most of the
    # frame uncorrected.
    undersized=np.zeros(9*7*2,np.float32)
    bad_field=MeshField(9,7,0.,step,undersized.ctypes.data_as(C.POINTER(C.c_float)))
    assert lib.hdrer_mesh_compute(
        ptr(source,U8),w,h,w*3,ptr(base,U8),w,h,w*3,
        9,7,step,C.byref(bad_field),C.byref(info))!=0
    status=lib.hdrer_mesh_compute(
        ptr(source,U8),w,h,w*3,ptr(base,U8),w,h,w*3,
        cols,rows,step,C.byref(field),C.byref(info))
    assert status==0, status
    assert field.nodes and field.cols==cols and field.rows==rows
    assert abs(field.scale-scale)<1e-9, field.scale
    assert info.model==6 and info.inliers>0
    assert np.isfinite(nodes).all()
    assert np.max(np.abs(nodes))<100
    # Mesh estimation and interpolation must share step-spaced coordinates.
    # A pure translation should remain spatially coherent across the grid.
    vectors=nodes.reshape(rows,cols,2)
    interior=vectors[1:-1,1:-1]
    assert np.max(np.std(interior,axis=(0,1)))<1.25, np.std(interior,axis=(0,1))

    # Zero local offsets must match the global transform for every strip.
    # Then a constant non-zero field must move pixels across the entire frame,
    # not only near the origin. Bilinear interpolation is exercised between nodes.
    lib.hdrer_mesh_warp_rows.argtypes=[
        U8,C.c_uint32,C.c_uint32,C.c_size_t,C.POINTER(MeshField),
        C.POINTER(C.c_double),C.c_uint32,C.c_uint32,C.c_uint32,C.c_uint32,U8,U8]
    lib.hdrer_warp_rows.argtypes=[
        U8,C.c_uint32,C.c_uint32,C.c_size_t,C.c_uint32,C.c_uint32,
        C.POINTER(C.c_double),C.c_uint32,C.c_uint32,U8,U8]
    transform=np.array([[1.,0.,0.],[0.,1.,13.],[0.,0.,1.]],np.float64)
    # The equality check below is for a ZERO residual field (see comment
    # above): computed residuals are sub-pixel but nonzero, and on white
    # noise any sub-pixel shift legitimately exceeds atol=1. Zero the
    # computed field first; the custom-field checks below overwrite it.
    computed=nodes.copy();nodes[:]=0
    mesh_color=np.empty_like(source);mesh_mask=np.empty((h,w),np.uint8)
    base_color=np.empty_like(source);base_mask=np.empty((h,w),np.uint8)
    for first in range(0,h,37):
        count=min(37,h-first)
        assert lib.hdrer_mesh_warp_rows(
            ptr(source,U8),w,h,w*3,C.byref(field),ptr(transform,C.POINTER(C.c_double)),
            w,h,first,count,ptr(mesh_color[first:],U8),ptr(mesh_mask[first:],U8))==0
        assert lib.hdrer_warp_rows(
            ptr(source,U8),w,h,w*3,w,h,ptr(transform,C.POINTER(C.c_double)),
            first,count,ptr(base_color[first:],U8),ptr(base_mask[first:],U8))==0
    np.testing.assert_allclose(mesh_color,base_color,atol=1)
    np.testing.assert_array_equal(mesh_mask,base_mask)
    # Computed full-flow field: with identity global transform it must
    # align the shifted source back onto the base (measured translation
    # (+4,-3) full-res px), i.e. be much closer to base than the raw source.
    nodes[:]=computed
    for first in range(0,h,37):
        count=min(37,h-first)
        assert lib.hdrer_mesh_warp_rows(
            ptr(source,U8),w,h,w*3,C.byref(field),None,
            w,h,first,count,ptr(mesh_color[first:],U8),ptr(mesh_mask[first:],U8))==0
    assert np.isfinite(mesh_color).all() and mesh_mask.mean()>200
    aligned=float(np.abs(mesh_color.astype(int)-base.astype(int)).mean())
    unaligned=float(np.abs(source.astype(int)-base.astype(int)).mean())
    assert aligned<unaligned*.8, (aligned,unaligned)

    for ry in range(rows):
        for rx in range(cols):
            index=(ry*cols+rx)*2
            nodes[index]=2.0+.01*min(rx*step,proxy_w-1)
            nodes[index+1]=-1.0+.005*min(ry*step,proxy_h-1)
    for first in range(0,h,37):
        count=min(37,h-first)
        assert lib.hdrer_mesh_warp_rows(
            ptr(source,U8),w,h,w*3,C.byref(field),None,
            w,h,first,count,ptr(mesh_color[first:],U8),ptr(mesh_mask[first:],U8))==0
    yy,xx=np.mgrid[:h,:w].astype(np.float32)
    # A linear displacement field should survive bilinear interpolation
    # between nodes, including well away from the top-left grid cells.
    expected=cv.remap(source,xx*1.01+2.0/scale,yy*1.005-1.0/scale,
                      cv.INTER_LINEAR,borderMode=cv.BORDER_CONSTANT)
    np.testing.assert_allclose(mesh_color[40:-40,40:-40],expected[40:-40,40:-40],atol=1)
    assert mesh_mask[100:-100,100:-100].mean()>.95


def handheld_registration_test(lib):
    """Geometry baseline: imperfect brackets, not a tripod-only image pair."""
    rng = np.random.default_rng(1701)
    h, w = 420, 640
    # Smooth textured scene with local high-contrast structure at several scales.
    scene = cv.GaussianBlur(rng.uniform(.025, .70, (h, w)).astype(np.float32), (5, 5), .9)
    for _ in range(120):
        x, y = rng.integers([12, 12], [w-12, h-12])
        cv.circle(scene, (int(x), int(y)), int(rng.integers(3, 12)), float(rng.uniform(.025, .85)), -1)
    scene = cv.GaussianBlur(scene, (3, 3), .5)

    def encode(linear, exposure):
        v = np.clip(linear * exposure, 0, 1)
        srgb = np.where(v <= .0031308, 12.92*v, 1.055*v**(1/2.4)-.055)
        return np.ascontiguousarray(np.repeat(np.round(srgb*255).astype(np.uint8)[..., None], 3, axis=2))

    target = encode(scene, 1.)
    points = np.float32([(x, y) for x in range(80, w-60, 80) for y in range(60, h-40, 60)]).reshape(-1, 1, 2)
    for ev_scale, angle, dx, dy, px, py in (
        (.47, 1.7, 12., -8., .000025, -.000020),
        (1.82, -1.3, -14., 9., -.000018, .000025),
    ):
        known = np.vstack([cv.getRotationMatrix2D((w/2, h/2), angle, 1.), [px, py, 1.]])
        known[:2, 2] += [dx, dy]
        observed = cv.warpPerspective(scene, known, (w, h), flags=cv.INTER_LINEAR)
        # Moving foreground: do not let it determine the global alignment.
        observed[135:193, 325:395] = .92 if ev_scale < 1 else .015
        source = encode(observed, ev_scale)
        result = np.zeros((3, 3), np.float64)
        info = Registration()
        assert lib.hdrer_register_pair(ptr(source,U8),w,h,w*3,ptr(target,U8),w,h,w*3,ptr(result,C.POINTER(C.c_double)),C.byref(info)) == 0
        expected = cv.perspectiveTransform(points, known)
        recovered = cv.perspectiveTransform(expected, result)
        errors = np.linalg.norm((recovered-points).reshape(-1,2), axis=1)
        median, p95 = np.percentile(errors, [50, 95])
        assert median < 1.5 and p95 < 3.0, (ev_scale, median, p95, info.model)
        color = np.empty_like(source)
        mask = np.empty((h,w), np.uint8)
        for first in range(0,h,37):
            rows = min(37,h-first)
            assert lib.hdrer_warp_rows(ptr(source,U8),w,h,w*3,w,h,ptr(result,C.POINTER(C.c_double)),first,rows,ptr(color[first:],U8),ptr(mask[first:],U8)) == 0
        coverage = np.count_nonzero(mask)/mask.size
        assert .85 < coverage < 1., coverage
        print(f"Handheld registration: exposure {ev_scale:.2f}, median {median:.3f}px, p95 {p95:.3f}px, coverage {coverage:.1%}")


def analysis_test(lib):
    class Analysis(C.Structure):
        _fields_=[("group_count",C.c_uint32),("duplicate_count",C.c_uint32),
                  ("ambiguous_pairs",C.c_uint32),("suggestion",C.c_int)]
    callback=C.CFUNCTYPE(C.c_int,C.c_void_p,C.c_uint32,C.c_uint32)
    P=C.POINTER(C.c_uint32)
    lib.hdrer_analyze_paths.argtypes=[C.POINTER(C.c_char_p),C.c_size_t,P,P,C.POINTER(Analysis),callback,C.c_void_p]
    @callback
    def progress(_,done,total):return 0
    @callback
    def cancel(_,done,total):return 1
    rng=np.random.default_rng(82)
    base=rng.integers(40,110,(320,480,3),np.uint8)
    with tempfile.TemporaryDirectory() as folder:
        paths=[]
        for i,(image,den) in enumerate(((base,125),(base*2,62),(base,125))):
            ok,png=cv.imencode(".png",image);assert ok
            tiff=exif("<",den);chunk=b"eXIf"+tiff
            data=png.tobytes()[:33]+struct.pack(">I",len(tiff))+chunk+struct.pack(">I",zlib.crc32(chunk))+png.tobytes()[33:]
            p=Path(folder)/f"{i}.png";p.write_bytes(data);paths.append(str(p).encode())
        ids=(C.c_uint32*3)();dups=(C.c_uint32*3)();report=Analysis()
        pair=(C.c_char_p*2)(*paths[:2])
        assert lib.hdrer_analyze_paths(pair,2,ids,dups,C.byref(report),cancel,None)!=0
        assert lib.hdrer_analyze_paths(pair,2,ids,dups,C.byref(report),progress,None)==0
        assert report.group_count==1 and report.suggestion==1 and report.duplicate_count==0
        all_paths=(C.c_char_p*3)(*paths)
        assert lib.hdrer_analyze_paths(all_paths,3,ids,dups,C.byref(report),progress,None)==0
        assert report.duplicate_count==1 and dups[2]==0 and ids[2]==ids[0] and report.suggestion==0

def project_test(lib):
    callback=C.CFUNCTYPE(C.c_int,C.c_void_p,C.c_uint32,C.c_uint32)
    lib.hdrer_project_create.argtypes=[C.c_char_p,C.POINTER(C.c_char_p),C.c_size_t,C.c_int]
    lib.hdrer_project_completed.argtypes=[C.c_char_p,C.POINTER(C.c_uint32)]
    lib.hdrer_project_run.argtypes=[C.c_char_p,C.c_uint32,callback,C.c_void_p]
    lib.hdrer_project_reset.argtypes=[C.c_char_p,C.c_uint32]
    @callback
    def progress(_,done,total):return 0
    @callback
    def cancel(_,done,total):return 1
    rng=np.random.default_rng(33)
    base=rng.integers(30,115,(320,480,3),np.uint8)
    with tempfile.TemporaryDirectory() as folder:
        parent=Path(folder);paths=[]
        for i,(image,den) in enumerate(((base,125),(base*2,62))):
            ok,png=cv.imencode(".png",image);assert ok
            tiff=exif("<",den);chunk=b"eXIf"+tiff
            data=png.tobytes()[:33]+struct.pack(">I",len(tiff))+chunk+struct.pack(">I",zlib.crc32(chunk))+png.tobytes()[33:]
            p=parent/f"{i}.png";p.write_bytes(data);paths.append(str(p).encode())
        root=parent/"project";r=str(root).encode()
        array=(C.c_char_p*2)(*paths);count=C.c_uint32()
        assert lib.hdrer_project_create(r,array,2,1)==0
        assert lib.hdrer_project_create(r,array,2,1)!=0
        assert lib.hdrer_project_run(r,2,progress,None)!=0
        assert lib.hdrer_project_run(r,0,cancel,None)!=0
        assert lib.hdrer_project_completed(r,C.byref(count))==0 and count.value==0
        for stage in range(5):
            assert lib.hdrer_project_run(r,stage,progress,None)==0,stage
            assert lib.hdrer_project_completed(r,C.byref(count))==0 and count.value==stage+1
        # Phase 4: all proof operators and color exports use the unchanged merge.
        class ViewStats(C.Structure):
            _fields_=[("width",C.c_uint32),("height",C.c_uint32),
                      ("covered",C.c_uint64),("shadows",C.c_uint64),("highlights",C.c_uint64),
                      ("histogram",C.c_uint64*256)]
        lib.hdrer_project_view_v2.argtypes=[C.c_char_p,C.c_char_p,C.c_float,C.c_int,C.c_int,C.c_int,C.c_char_p,C.POINTER(ViewStats)]
        lib.hdrer_project_view_v3.argtypes=[C.c_char_p,C.c_char_p,C.c_float,C.c_int,C.c_int,C.c_int,C.c_char_p,C.c_uint32,C.POINTER(ViewStats)]
        lib.hdrer_project_gpu_proof_v1.argtypes=[C.c_char_p,C.c_char_p,C.c_uint32]
        lib.hdrer_project_export_v2.argtypes=[C.c_char_p,C.c_char_p,C.c_int,C.c_int,C.c_int,C.c_int,C.c_int,C.c_float,C.c_char_p,C.c_char_p]
        lib.hdrer_project_inspect_v1.argtypes=[C.c_char_p,C.c_uint32,C.c_uint32,F32,C.POINTER(C.c_uint8)]
        original=(root/"merge/hdr.f32").read_bytes()
        coverage=(root/"merge/mask.u8").read_bytes()
        master_before=(root/"master/panorama.hdr").read_bytes()
        stats=ViewStats()
        for tone in range(6):
            proof=parent/f"proof-{tone}.png"
            assert lib.hdrer_project_view_v2(r,bytes(proof),0,tone,0,0,None,C.byref(stats))==0,tone
            assert sum(stats.histogram)==stats.covered==sum(v!=0 for v in coverage)
            assert cv.imread(str(proof),cv.IMREAD_UNCHANGED).shape==(stats.height,stats.width,3)
        # Fast proofs are sampled only; source-size metadata and original
        # buffers remain unchanged. Full-size v3 must match the legacy v2.
        fast=parent/"fast-proof.png"
        assert lib.hdrer_project_view_v3(r,bytes(fast),0,0,0,0,None,256,C.byref(stats))==0
        fast_image=cv.imread(str(fast),cv.IMREAD_UNCHANGED)
        assert (stats.width,stats.height)==(base.shape[1],base.shape[0])
        assert max(fast_image.shape[:2])==256
        assert 0<stats.covered==sum(stats.histogram)<=fast_image.shape[0]*fast_image.shape[1]
        assert stats.covered<sum(v!=0 for v in coverage)
        full=parent/"full-proof.png"
        assert lib.hdrer_project_view_v3(r,bytes(full),0,0,0,0,None,0,C.byref(stats))==0
        np.testing.assert_array_equal(cv.imread(str(full)),cv.imread(str(parent/"proof-0.png")))
        assert lib.hdrer_project_view_v3(r,bytes(parent/"bad-proof.png"),0,0,0,0,None,255,C.byref(stats))!=0
        texture=parent/"shader.rgba"
        assert lib.hdrer_project_gpu_proof_v1(r,bytes(texture),256)==0
        packed=texture.read_bytes()
        magic,pw,ph,hdr_flag=struct.unpack_from("<4sIII",packed)
        assert magic==b"HGP1" and max(pw,ph)==256 and hdr_flag==1
        assert len(packed)==16+pw*ph*8
        rgba=np.frombuffer(packed[16:],np.uint8).reshape(ph,pw,2,4)
        assert np.array_equal(rgba[:,:,0,3],rgba[:,:,1,3])
        assert set(np.unique(rgba[:,:,0,3])).issubset({0,255})
        assert lib.hdrer_project_gpu_proof_v1(r,bytes(texture),256)!=0
        assert texture.read_bytes()==packed
        assert lib.hdrer_project_gpu_proof_v1(r,bytes(parent/"oversized.rgba"),1025)!=0
        yy,xx=divmod(next(i for i,v in enumerate(coverage) if v),stats.width)
        pixel=np.empty(3,np.float32);valid=C.c_uint8()
        assert lib.hdrer_project_inspect_v1(r,xx,yy,ptr(pixel,F32),C.byref(valid))==0 and valid.value
        np.testing.assert_array_equal(pixel,np.frombuffer(original,np.float32).reshape(stats.height,stats.width,3)[yy,xx])
        cube=parent/"swap.cube"
        cube.write_text("LUT_3D_SIZE 2\n"+"".join(f"{b} {g} {rr}\n" for b in range(2) for g in range(2) for rr in range(2)))
        assert lib.hdrer_project_view_v2(r,bytes(parent/"lut.png"),0,0,0,0,bytes(cube),C.byref(stats))==0
        color_tiff=parent/"p3.tiff"
        assert lib.hdrer_project_export_v2(r,bytes(color_tiff),1,0,1,0,4,0,None,None)==0
        color=color_tiff.read_bytes()
        assert color[:4]==b"II*\x00"
        entry_count=struct.unpack_from("<H",color,8)[0]
        entries={entry[0]:entry[1:] for entry in (struct.unpack_from("<HHII",color,10+i*12) for i in range(entry_count))}
        _,length,offset=entries[34675]
        profile=color[offset:offset+length]
        assert profile[36:40]==b"acsp"
        custom=parent/"custom.icc";custom.write_bytes(profile)
        assert lib.hdrer_project_export_v2(r,bytes(parent/"custom.tiff"),1,0,0,0,4,0,None,bytes(custom))==0
        assert lib.hdrer_project_export_v2(r,bytes(parent/"aces.exr"),0,0,5,5,0,0,None,None)==0
        assert lib.hdrer_project_export_v2(r,bytes(parent/"pq.tiff"),1,0,4,4,4,0,None,None)==0
        assert lib.hdrer_project_export_v2(r,bytes(color_tiff),1,0,1,0,4,0,None,None)!=0
        assert color_tiff.read_bytes()==color
        assert (root/"merge/hdr.f32").read_bytes()==original
        assert (root/"merge/mask.u8").read_bytes()==coverage
        assert (root/"master/panorama.hdr").read_bytes()==master_before
        import rgbe
        hdr=rgbe.read(root/"master/panorama.hdr")
        assert hdr.shape==base.shape and np.isfinite(hdr).all()
        preview=cv.imread(str(root/"preview/preview.png"),cv.IMREAD_UNCHANGED)
        assert preview.shape==base.shape and preview.dtype==np.uint16
        original=(root/"master/panorama.hdr").read_bytes()
        assert lib.hdrer_project_reset(r,4)==0
        assert not (root/"preview").exists()
        assert lib.hdrer_project_run(r,4,progress,None)==0
        assert (root/"master/panorama.hdr").read_bytes()==original
        # Persisted tone exposure changes display derivatives, not linear master.
        assert lib.hdrer_project_reset(r,4)==0
        tuning=root/"bracket.v1"
        tuning.write_text("1 9 1 0")
        assert lib.hdrer_project_run(r,4,progress,None)!=0
        tuning.write_text("1 1 1 1")
        assert lib.hdrer_project_run(r,4,progress,None)==0
        brighter=cv.imread(str(root/"preview/preview.png"),cv.IMREAD_UNCHANGED)
        assert brighter.mean()>preview.mean()
        assert (root/"master/panorama.hdr").read_bytes()==original
        lib.hdrer_project_view_v1.argtypes=[C.c_char_p,C.c_char_p,C.c_float]
        inspection=parent/"inspection.png"
        assert lib.hdrer_project_view_v1(r,bytes(inspection),-1)==0
        np.testing.assert_array_equal(cv.imread(str(inspection),cv.IMREAD_UNCHANGED),preview)
        lib.hdrer_project_export_v1.argtypes=[C.c_char_p,C.c_char_p,C.c_int,C.c_int]
        tiff=parent/"tuned.tiff"
        assert lib.hdrer_project_export_v1(r,bytes(tiff),1,0)==0
        np.testing.assert_array_equal(cv.imread(str(tiff),cv.IMREAD_UNCHANGED)[...,:3],brighter)
        # An unsaved recipe must never mutate the saved project.
        lib.hdrer_editor_v1.argtypes=[C.c_char_p]*3+[C.c_int]*3
        grade=[0,1,1]+[0]*15+[0,.25,.5,.75,1]*4+[0]*18
        grade[15]=-.5
        grade[20]=.6
        grade[10]=.25
        grade[38]=.1
        recipe=("2 0 0 0 0 0 0 0 "+" ".join(map(str,grade))+"\n").encode()
        proof=parent/"grade-proof.png"
        assert lib.hdrer_editor_v1(r,bytes(proof),recipe,0,2048,0)==0
        assert not (root/"develop.v1").exists()
        assert lib.hdrer_editor_v1(r,bytes(proof),recipe,0,2048,0)!=0
        assert lib.hdrer_editor_v1(r,bytes(parent/"bad.png"),recipe+b" 0",0,2048,0)!=0
        assert lib.hdrer_project_reset(r,4)==0
        (root/"develop.v1").write_bytes(recipe)
        assert lib.hdrer_project_run(r,4,progress,None)==0
        saved=cv.imread(str(root/"preview/preview.png"),cv.IMREAD_UNCHANGED)
        np.testing.assert_array_equal(cv.imread(str(proof),cv.IMREAD_UNCHANGED),saved)
        assert (root/"master/panorama.hdr").read_bytes()==original
        graded=parent/"grade.tiff"
        assert lib.hdrer_project_export_v2(r,bytes(graded),1,0,0,0,0,0,None,None)==0
        np.testing.assert_array_equal(cv.imread(str(graded),cv.IMREAD_UNCHANGED)[...,:3],saved)
        (root/"develop.v1").unlink()
        # A single imported image requires no merge and retains 16-bit output.
        copy=parent/"single-copy.png"
        assert lib.hdrer_editor_v1(paths[0],bytes(copy),recipe,1,0,0)==0
        rendered=cv.imread(str(copy),cv.IMREAD_UNCHANGED)
        assert rendered.shape==base.shape and rendered.dtype==np.uint16
        split=parent/"red-proof.png"
        assert lib.hdrer_editor_v1(paths[0],bytes(split),recipe,1,2048,1)==0
        isolated=cv.imread(str(split),cv.IMREAD_UNCHANGED)
        for k in range(3):np.testing.assert_array_equal(isolated[...,k],rendered[...,2])
        tuning.unlink()
        assert lib.hdrer_project_reset(r,2)==0
        assert lib.hdrer_project_completed(r,C.byref(count))==0 and count.value==2
        assert (root/"input/0").read_bytes()==Path(paths[0].decode()).read_bytes()
        assert not (root/"master").exists()
        edits = root/"edits.v1"
        edits.write_text("2\n1 0 0 0 0 0\n")
        assert lib.hdrer_project_run(r,2,progress,None)!=0
        edits.write_text("2\n" + "1 0 0 0 0 0\n"*2)
        for stage in range(2,5):
            assert lib.hdrer_project_run(r,stage,progress,None)==0
        adjusted = rgbe.read(root/"master/panorama.hdr")
        np.testing.assert_allclose(adjusted,hdr*2,rtol=.01,atol=.01)
        assert (root/"input/0").read_bytes()==Path(paths[0].decode()).read_bytes()
        # Shared editor recipe: exactly one EV of gain on each observation.
        assert lib.hdrer_project_reset(r,2)==0
        base_row=[0.]*34
        for i in (26,27,31,32):base_row[i]=1.
        prefix=" ".join(map(str,base_row))+" | "
        row=prefix+"1 1 0 0 0 0 0 0"
        edits.write_text("2\n"+(row+"\n")*2)
        for stage in range(2,5):
            assert lib.hdrer_project_run(r,stage,progress,None)==0
        np.testing.assert_allclose(rgbe.read(root/"master/panorama.hdr"),adjusted,rtol=.01,atol=.01)
        assert lib.hdrer_project_reset(r,2)==0
        row=prefix+recipe.decode().strip()
        edits.write_text("2\n"+row+"\n"+prefix+"2 0 0\n")
        assert lib.hdrer_project_run(r,2,progress,None)!=0
        edits.write_text("2\n"+row+"\n"+prefix.split("|")[0]+"\n")
        assert lib.hdrer_project_run(r,2,progress,None)==0
        single=parent/"input-edit.png"
        assert lib.hdrer_editor_v1(paths[0],bytes(single),("input "+row).encode(),1,0,0)==0
        assert cv.imread(str(single),cv.IMREAD_UNCHANGED).mean()>0
        extended=grade.copy()
        extended[1]=5;extended[7]=2.5;extended[38]=-7
        row=prefix+"2 9 0 1.25 0 0 0 0 "+" ".join(map(str,extended))
        assert lib.hdrer_editor_v1(paths[0],bytes(parent/"typed.png"),("input "+row).encode(),1,0,0)==0
        assert lib.hdrer_editor_v1(r,bytes(parent/"typed-project.png"),row.split("|")[1].encode(),0,1024,0)==0
        # v3 smooth point curve and local inverted mask. A mask overlay is proof-only.
        knots="3 0 0 .5 .72 1 1 0 0 0"
        local="1 0 1 1 .5 .5 .25 .25 0 .4 1 -1 0 0 0 0 0 1 0"
        v3=("3 0 0 0 0 0 0 0 "+" ".join(map(str,grade))+" "+knots+" "+local).encode()
        v3path=parent/"mask-grade.png"
        overlay=parent/"coverage.png"
        assert lib.hdrer_editor_v1(r,bytes(v3path),v3,0,2048,0)==0
        assert lib.hdrer_editor_v1(r,bytes(overlay),v3,0,2048,4)==0
        plain=cv.imread(str(v3path),cv.IMREAD_UNCHANGED)
        highlighted=cv.imread(str(overlay),cv.IMREAD_UNCHANGED)
        assert np.any(plain!=highlighted)
        center=(plain.shape[0]//2,plain.shape[1]//2)
        np.testing.assert_array_equal(plain[center],highlighted[center])
        assert lib.hdrer_editor_v1(r,bytes(parent/"broken.png"),v3[:-3],0,2048,0)!=0
        assert lib.hdrer_editor_v1(paths[0],bytes(parent/"masked-input.png"),b"input "+prefix.encode()+v3,1,0,0)==0
        # Colors straddling 0 degrees, then green, neutral and dark red.
        samples=parent/"qualifier.png"
        patches=np.array([[[0,0,255],[18,0,255],[0,18,255],[0,255,0],[120,120,120],[0,0,12]]],np.uint8)
        assert cv.imwrite(str(samples),np.repeat(np.repeat(patches,16,0),16,1))
        neutral=[0,1,1]+[0]*15+[0,.25,.5,.75,1]*4+[0]*18
        key="5 1 0 0 .4 .05 1 .05 .08 1 -1 0 0 0 0 .25 .75 4 .08 0 0 0 .5 .5 .35 .35 0 .2 1 0"
        recipe3=("3 0 0 0 0 0 0 0 "+" ".join(map(str,neutral))+" 0 0 0 0 1 "+key).encode()
        input3=b"input "+prefix.encode()+recipe3
        def render_key(mode):
            target=parent/f"key-{mode}.png"
            assert lib.hdrer_editor_v1(bytes(samples),bytes(target),input3,1,512,mode)==0
            return cv.imread(str(target),cv.IMREAD_UNCHANGED)[8,8::16]
        matte=render_key(16)
        assert np.all(matte[:3]>65530) and np.all(matte[3:]==0),matte
        clean=render_key(28)
        actual=render_key(0)
        assert actual[0,2]<clean[0,2] and clean[0,2]>65530
        np.testing.assert_array_equal(actual[3:],clean[3:])
        assert lib.hdrer_editor_v1(bytes(samples),bytes(parent/"invalid-key.png"),input3,1,0,16)!=0
        assert lib.hdrer_editor_v1(r,bytes(parent/"project-key.png"),recipe3,0,1024,16)==0
        # Compose a color key with a spatial window. Matte and final render
        # must use identical group algebra, including when a child is selected.
        radial="0 1 0 .333333 .5 .14 1 0 .01 1 0 0 0 0 0 0 1 0"
        group=("4 0 0 0 0 0 0 0 "+" ".join(map(str,neutral))+" 0 0 0 0 2 "+key+" "+radial+" -1 ")
        def combined(op,mode):
            target=parent/f"combined-{op}-{mode}.png"
            recipe=b"input "+prefix.encode()+(group+str(op)).encode()
            assert lib.hdrer_editor_v1(bytes(samples),bytes(target),recipe,1,512,mode)==0
            return cv.imread(str(target),cv.IMREAD_UNCHANGED)[8,8::16]
        union,subtract,intersect=(combined(op,16) for op in range(3))
        # At patch centers the radial window selects patches 1 and 2.
        assert np.all(union[:3]>65530) and np.all(union[3:]==0),union
        assert np.all(subtract[0]>65530) and np.all(subtract[1:]==0),subtract
        assert np.all(intersect[1:3]>65530) and np.all(intersect[[0,3,4,5]]==0),intersect
        np.testing.assert_array_equal(combined(2,17),intersect)
        final=combined(2,0)
        assert np.all(final[1:3,2]<clean[1:3,2])
        np.testing.assert_array_equal(final[[0,3,4,5]],clean[[0,3,4,5]])
        assert lib.hdrer_editor_v1(bytes(samples),bytes(parent/"cycle.png"),
            b"input "+prefix.encode()+(group.rstrip().rsplit(" ",1)[0]+" 3 2").encode(),1,512,16)!=0
        # Full editor schema: rotate the registered observations by 180 degrees
        # and mask the right half. Reference color/mask are exact at 180 degrees.
        ref=int((root/"register/size.txt").read_text().split()[2])
        before=np.fromfile(root/f"register/{ref}/bgr.u8",np.uint8).reshape(base.shape)
        assert lib.hdrer_project_reset(r,0)==0
        values=[0.0]*34
        values[26]=values[27]=1.0
        values[28]=1.0
        values[31]=.5;values[32]=1.0;values[33]=180.0
        row=" ".join(map(str,values))
        edits.write_text("2\n"+row+"\n"+row+"\n")
        assert lib.hdrer_project_run(r,0,progress,None)==0
        ref2=int((root/"register/size.txt").read_text().split()[2])
        assert ref2==ref
        after=np.fromfile(root/f"register/{ref}/bgr.u8",np.uint8).reshape(base.shape)
        mask=np.fromfile(root/f"register/{ref}/mask.u8",np.uint8).reshape(base.shape[:2])
        np.testing.assert_array_equal(after,before[::-1,::-1])
        assert np.all(mask[:,:mask.shape[1]//2]==255)
        assert np.all(mask[:,mask.shape[1]//2:]==0)
        assert lib.hdrer_project_run(r,1,progress,None)==0
        assert lib.hdrer_project_run(r,2,progress,None)==0
        assert (root/"input/0").read_bytes()==Path(paths[0].decode()).read_bytes()
    local_bracket_project_test(lib,progress)
    stack_project_test(lib,progress,cancel)
    grouped_project_test(lib,callback,progress,cancel)
    print("Native project: frozen inputs, stage order, cancellation, export and rerun verified")


def local_bracket_project_test(lib, progress):
    """Exercise quality-mode registration with a controlled local depth shift."""
    h,w=420,640
    rng=np.random.default_rng(3491)
    scene=cv.GaussianBlur(rng.uniform(.025,.65,(h,w)).astype(np.float32),(3,3),.65)
    for _ in range(180):
        x,y=rng.integers([10,10],[w-10,h-10])
        cv.circle(scene,(int(x),int(y)),int(rng.integers(3,11)),float(rng.uniform(.025,.70)),-1)
    Y,X=np.indices((h,w),dtype=np.float32)
    transition=np.clip((X-350)/30,0,1)*np.clip((Y-160)/30,0,1)
    observed=cv.remap(scene,X+3.2*transition,Y-1.6*transition,cv.INTER_LINEAR)
    def encode(v, t):
        v=np.clip(v*t,0,1)
        srgb=np.where(v<=.0031308,12.92*v,1.055*v**(1/2.4)-.055)
        return np.repeat(np.round(srgb*255).astype(np.uint8)[...,None],3,axis=2)
    with tempfile.TemporaryDirectory() as folder:
        parent=Path(folder);paths=[]
        for i,(image,den) in enumerate(((encode(scene,1.),125),(encode(observed,1.5625),80))):
            ok,png=cv.imencode(".png",image);assert ok
            tiff=exif("<",den);chunk=b"eXIf"+tiff
            data=png.tobytes()[:33]+struct.pack(">I",len(tiff))+chunk+struct.pack(">I",zlib.crc32(chunk))+png.tobytes()[33:]
            f=parent/f"{i}.png";f.write_bytes(data);paths.append(bytes(f))
        errors=[]
        for quality, strength in ((False,0),(True,1),(True,0)):
            root=parent/f'{int(quality)}-{strength}';r=bytes(root)
            assert lib.hdrer_project_create(r,(C.c_char_p*2)(*paths),2,1)==0
            if quality:
                (root/"quality.v1").write_text("1 0 0")
                (root/"bracket.v1").write_text(f"{strength} 1 1 0")
            assert lib.hdrer_project_run(r,0,progress,None)==0
            _,_,ref=map(int,(root/"register/size.txt").read_text().split())
            valid=np.ones((h,w),bool)
            linear=[]
            for i,exposure in enumerate((1.,1.5625)):
                directory=root/"register"/str(i)
                raw=np.fromfile(directory/"bgr.u8",np.uint8).reshape(h,w,3)/255.
                valid&=np.fromfile(directory/"mask.u8",np.uint8).reshape(h,w)!=0
                linear.append(np.where(raw<=.04045,raw/12.92,((raw+.055)/1.055)**2.4)/exposure)
            assert valid.mean()>.90
            d=np.abs(linear[0]-linear[1]).mean(axis=2)
            roi=np.zeros((h,w),bool);roi[35:-35,35:-35]=True
            errors.append(float(np.mean(d[valid&roi])))
            if quality:
                controls=int((root/"register"/str(1-ref)/"bracket-local.txt").read_text().split()[0])
                assert (controls>=3 if strength else controls==0),controls
        print("Local bracket radiance disagreement global/local",errors)
        assert errors[1]<=errors[0]*1.02,errors
        np.testing.assert_allclose(errors[2],errors[0],rtol=1e-6)


def stack_project_test(lib,progress,cancel):
    lib.hdrer_project_create_stack.argtypes=[C.c_char_p,C.POINTER(C.c_char_p),C.c_size_t,C.c_int]
    rng=np.random.default_rng(22)
    base=rng.integers(30,220,(320,480,3),np.uint8)
    with tempfile.TemporaryDirectory() as folder:
        parent=Path(folder); paths=[]
        for i in range(3):
            ok,png=cv.imencode(".png",base);assert ok
            tiff=exif("<",125);chunk=b"eXIf"+tiff
            data=png.tobytes()[:33]+struct.pack(">I",len(tiff))+chunk+struct.pack(">I",zlib.crc32(chunk))+png.tobytes()[33:]
            p=parent/f"{i}.png";p.write_bytes(data);paths.append(str(p).encode())
        array=(C.c_char_p*3)(*paths)
        root=parent/"stack";r=str(root).encode()
        assert lib.hdrer_project_create_stack(r,array,3,1)==0
        assert lib.hdrer_project_run(r,0,cancel,None)!=0
        for stage in range(5):
            assert lib.hdrer_project_run(r,stage,progress,None)==0,stage
        image=cv.imread(str(root/"master/stack.png"),cv.IMREAD_UNCHANGED)
        assert image.dtype==np.uint16 and image.shape==base.shape
        np.testing.assert_allclose(image[5:-5,5:-5],base[5:-5,5:-5].astype(np.uint16)*257,atol=1)
        assert not (root/"master/panorama.hdr").exists()
        assert lib.hdrer_project_reset(r,2)==0
        assert (root/"input/0").read_bytes()==Path(paths[0].decode()).read_bytes()
        assert lib.hdrer_project_run(r,2,progress,None)==0
        # Metadata-free display compositing: preserve unclipped additive float.
        plain=parent/"plain.png"
        assert cv.imwrite(str(plain),base)
        duplicate=(C.c_char_p*3)(bytes(plain),bytes(plain),bytes(plain))
        added=parent/"added"
        assert lib.hdrer_project_create_stack(bytes(added),duplicate,3,3)==0
        (added/"stack.v1").write_text("0 1 -2")
        for stage in range(5):
            assert lib.hdrer_project_run(bytes(added),stage,progress,None)==0,stage
        linear=np.fromfile(added/"merge/hdr.f32",np.float32).reshape(base.shape)
        assert linear.max()>1
        display=cv.imread(str(added/"master/stack.png"),cv.IMREAD_UNCHANGED)
        assert display.dtype==np.uint16 and display.max()<65535
        assert not (added/"master/panorama.hdr").exists()

def grouped_project_test(lib,callback,progress,cancel):
    lib.hdrer_project_create_grouped.argtypes=[C.c_char_p,C.POINTER(C.c_char_p),C.c_size_t,C.POINTER(C.c_uint32),C.c_size_t,C.c_int]
    rng=np.random.default_rng(719)
    h,w=360,480
    scene=rng.integers(30,115,(h,680,3),np.uint8)
    scene=cv.GaussianBlur(scene,(3,3),.55)
    with tempfile.TemporaryDirectory() as folder:
        parent=Path(folder);paths=[]
        # Unordered angles, each with two distinct exposures.
        for offset in (200,0):
            base=np.ascontiguousarray(scene[:,offset:offset+w])
            for image,den in ((base,125),(base*2,62)):
                ok,png=cv.imencode(".png",image);assert ok
                tiff=exif("<",den);chunk=b"eXIf"+tiff
                data=png.tobytes()[:33]+struct.pack(">I",len(tiff))+chunk+struct.pack(">I",zlib.crc32(chunk))+png.tobytes()[33:]
                p=parent/f"{len(paths)}.png";p.write_bytes(data);paths.append(str(p).encode())
        root=parent/"panorama";r=str(root).encode()
        array=(C.c_char_p*4)(*paths);groups=(C.c_uint32*2)(2,2);count=C.c_uint32()
        direct=parent/"single"
        singles=(C.c_char_p*2)(*paths[::2])
        sizes=(C.c_uint32*2)(1,1)
        assert lib.hdrer_project_create_grouped(bytes(direct),singles,2,sizes,2,1)!=0
        assert lib.hdrer_project_create_grouped(bytes(direct),singles,2,sizes,2,3)==0
        for stage in range(5):
            assert lib.hdrer_project_run(bytes(direct),stage,progress,None)==0,stage
        image=cv.imread(str(direct/"master/panorama.png"),cv.IMREAD_UNCHANGED)
        assert image.dtype==np.uint16 and 670<=image.shape[1]<=690
        assert (direct/"merge/quality-0.txt").exists()
        compound=parent/'compound'
        assert lib.hdrer_project_create_grouped(bytes(compound),array,4,groups,2,5)==0
        (compound/'composites.v1').write_text('2 0\n0 1 3\n0 1 -1\n')
        assert lib.hdrer_project_run(bytes(compound),0,progress,None)!=0
        (compound/'composites.v1').write_text('2 0\n0 1 3\n0 1 8\n')
        for stage in range(5):
            assert lib.hdrer_project_run(bytes(compound),stage,progress,None)==0,stage
        comp=cv.imread(str(compound/'master/panorama.png'),cv.IMREAD_UNCHANGED)
        assert comp.dtype==np.uint16 and 670<=comp.shape[1]<=690
        assert not (compound/'master/panorama.hdr').exists()
        lib.hdrer_project_export_v1.argtypes=[C.c_char_p,C.c_char_p,C.c_int,C.c_int]
        tiff=parent/"quality.tiff";exr=parent/"quality.exr"
        assert lib.hdrer_project_export_v1(bytes(direct),bytes(tiff),1,1)==0
        assert lib.hdrer_project_export_v1(bytes(direct),bytes(exr),0,0)==0
        rgba=cv.imread(str(tiff),cv.IMREAD_UNCHANGED)
        assert rgba is not None and rgba.dtype==np.uint16 and rgba.shape[2]==4
        assert np.all(rgba[:,:,3]==65535)
        data=exr.read_bytes()
        assert struct.unpack_from("<II",data)==(20000630,2)
        pos=8;attrs={}
        while data[pos]:
            end=data.index(0,pos);name=data[pos:end].decode();pos=end+1
            end=data.index(0,pos);pos=end+1
            size=struct.unpack_from("<I",data,pos)[0];pos+=4
            attrs[name]=data[pos:pos+size];pos+=size
        _,_,x,y=struct.unpack("<iiii",attrs['dataWindow'])
        width,height=x+1,y+1
        assert width==image.shape[1] and height==image.shape[0]
        offset=struct.unpack_from("<Q",data,pos+1)[0]
        assert struct.unpack_from("<II",data,offset)==(0,width*16)
        row=np.frombuffer(data,dtype="<f4",count=width*4,offset=offset+8).reshape(4,width)
        mask=np.fromfile(direct/"merge/mask.u8",np.uint8).reshape(height,width)
        linear=np.fromfile(direct/"merge/hdr.f32",np.float32).reshape(height,width,3)
        np.testing.assert_array_equal(row[0],mask[0]!=0)
        np.testing.assert_allclose(row[1:].T,linear[0]*(mask[0,:,None]!=0),atol=1e-7)
        assert lib.hdrer_project_export_v1(bytes(direct),bytes(exr),0,0)!=0
        assert exr.read_bytes()==data
        # Ordinary JPEG inputs, with a known small display exposure offset.
        jp=parent/"view-a.jpg";jq=parent/"view-b.jpg"
        assert cv.imwrite(str(jp),scene[:,200:200+w])
        assert cv.imwrite(str(jq),np.round(scene[:,:w]*1.10).astype(np.uint8))
        balanced=parent/"balanced"
        assert lib.hdrer_project_create_grouped(bytes(balanced),(C.c_char_p*2)(bytes(jp),bytes(jq)),2,sizes,2,3)==0
        (balanced/"quality.v1").write_text("1 1 0")
        for stage in range(3):
            assert lib.hdrer_project_run(bytes(balanced),stage,progress,None)==0,stage
        gains=(balanced/"merge/balance.txt").read_text().splitlines()
        correction=list(map(float,gains[1].split()[-3:]))
        assert all(.70<g<.95 for g in correction),correction
        assert (balanced/"merge/mesh.txt").is_file()
        bad=(C.c_uint32*2)(3,2)
        assert lib.hdrer_project_create_grouped(r,array,4,bad,2,1)!=0 and not root.exists()
        assert lib.hdrer_project_create_grouped(r,array,4,groups,2,1)==0
        settings=root/"brackets.v2"
        settings.write_text("1 0\n0 1 1 1\n")
        assert lib.hdrer_project_run(r,0,progress,None)!=0
        settings.write_text("2 0\n0 1 1 1\n0 1 1 2\n")
        for stage in range(5):
            assert lib.hdrer_project_run(r,stage,progress,None)==0,stage
            assert lib.hdrer_project_completed(r,C.byref(count))==0 and count.value==stage+1
        import rgbe
        hdr=rgbe.read(root/"master/panorama.hdr")
        assert 670<=hdr.shape[1]<=690 and 355<=hdr.shape[0]<=370,hdr.shape
        report=(root/"merge/geometry.txt").read_text().splitlines()
        assert len(report)==3 and float(report[0].split()[-1])>.9
        assert (root/"calibrate/response.f32").stat().st_size==768*4
        assert not (root/"merge/angle-0").exists()
        assert lib.hdrer_project_reset(r,2)==0
        assert lib.hdrer_project_completed(r,C.byref(count))==0 and count.value==2
        assert lib.hdrer_project_run(r,2,cancel,None)!=0
        assert not (root/"pending-merge").exists()
        assert (root/"input/3").read_bytes()==Path(paths[3].decode()).read_bytes()
        (root/"quality.v1").write_text("1 1 0")
        assert lib.hdrer_project_run(r,2,progress,None)==0
        assert (root/"merge/balance.txt").is_file()
        assert (root/"merge/mesh.txt").is_file()
        assert float((root/"merge/geometry.txt").read_text().splitlines()[0].split()[-1])>.9
        print("Grouped panorama: common response, full canvas, cancellation and rerun passed")


if __name__=="__main__":run(sys.argv[1])
