"""Exercise the actual LibRaw/FFI path using deterministic uncompressed Bayer DNG."""
import ctypes as C
from pathlib import Path
from struct import pack
from tempfile import TemporaryDirectory
import sys
import os
import numpy as np


class PhotoInfo(C.Structure):
    _fields_ = [
        ('width', C.c_uint32), ('height', C.c_uint32), ('orientation', C.c_uint32),
        ('seconds', C.c_double), ('f_number', C.c_double), ('iso', C.c_double),
        ('present', C.c_uint32), ('make', C.c_char * 128),
        ('model', C.c_char * 128), ('lens', C.c_char * 128),
        ('focal_mm', C.c_double), ('white_balance', C.c_uint32),
        ('color_space', C.c_uint32),
    ]


def dng(path, ev, iso=100, flip=1, shift=0):
    w, h = 640, 480
    rng = np.random.default_rng(515)
    y, x = np.indices((h, w))
    signal = rng.integers(80, 790, (h//8, w//8))[y//8, x//8]
    signal[80:160, 80:160] = 1200
    signal[180:240, 80:160] = 4095
    signal[260:320, 80:160] = 501
    signal[340:400, 80:160] = 502
    if shift:
        # Shift both the texture and the photometric patches together.
        signal = np.roll(signal, shift, axis=1)
    pixels = np.minimum(signal*ev, 4095).astype('<u2').tobytes()
    tags = {}

    def field(tag, kind, data):
        if kind == 2:
            data = data.encode() + b'\0'
        elif kind in (5, 10):
            data = b''.join(pack('<ii', a, b) for a, b in data)
        else:
            data = pack('<' + {1:'B', 3:'H', 4:'I'}[kind]*len(data), *data)
        tags[tag] = kind, len(data)//{1:1, 2:1, 3:2, 4:4, 5:8, 10:8}[kind], data

    for k,v in {256:w, 257:h, 273:4096, 278:h, 279:len(pixels), 50717:4095}.items():
        field(k, 4, [v])
    for k,v in {258:16, 259:1, 262:32803, 274:flip, 277:1, 284:1,
                50714:0, 50778:21}.items():
        field(k, 3, [v])
    field(34665, 4, [2048])
    field(271, 2, 'HDRer')
    field(272, 2, 'Synthetic')
    field(33421, 3, [2, 2])
    field(33422, 1, [0, 1, 1, 2])
    field(33434, 5, [(ev, 100)])
    field(33437, 5, [(4, 1)])
    field(50706, 1, [1, 4, 0, 0])
    field(50707, 1, [1, 1, 0, 0])
    field(50708, 2, 'HDRer Synthetic')
    field(50721, 10, [(v, 10000) for v in
          (32405, -15371, -4985, -9693, 18760, 415, 556, -2040, 10572)])
    field(50728, 5, [(1, 1)]*3)
    header = b'II'+pack('<HIH', 42, 8, len(tags))
    extra = b''
    base = 14+12*len(tags)
    for tag,(kind,count,data) in sorted(tags.items()):
        header += pack('<HHI', tag, kind, count)
        if len(data) <= 4:
            header += data.ljust(4, b'\0')
        else:
            header += pack('<I', base+len(extra))
            extra += data + b'\0'*(len(data)%2)
    path.write_bytes((header+b'\0'*4+extra).ljust(2048,b'\0')+
                     pack('<HHHIHIH',1,34855,3,1,iso,0,0).ljust(2048,b'\0')+pixels)


def test(lib, root):
    assert lib.hdrer_raw_version_v1() > 0
    files = [root/f'{i}.dng' for i in range(3)]
    for f,ev in zip(files, [1, 2, 4]):
        dng(f, ev)
    paths = (C.c_char_p*3)(*(bytes(f) for f in files))
    # Group from sensor proxies even without an embedded JPEG or filename hints.
    ids = (C.c_uint32*3)()
    duplicates = (C.c_uint32*3)()
    report = (C.c_uint32*4)()
    assert lib.hdrer_analyze_paths(paths,3,ids,duplicates,report,None,None)==0
    assert report[0] == 1 and report[1] == 0 and list(ids)==[0,0,0], (list(report),list(ids))
    lib.hdrer_raw_preview_v1.argtypes=[C.c_char_p,C.c_char_p]
    preview=root/'raw-preview.png'
    assert lib.hdrer_raw_preview_v1(bytes(files[0]),bytes(preview))==0
    assert preview.read_bytes()[:8]==b'\x89PNG\r\n\x1a\n'
    import struct
    assert struct.unpack(">II",preview.read_bytes()[16:24])==(640,480)
    # Explicit thumbnail output is bounded, even with no embedded JPEG.
    import cv2
    original_bytes = files[0].read_bytes()
    thumbnail = root/'raw-preview.hdrer-thumb.jpg'
    assert lib.hdrer_raw_preview_v1(bytes(files[0]),bytes(thumbnail))==0
    small = cv2.imread(str(thumbnail))
    assert small is not None and small.shape[:2] == (240, 320), getattr(small, 'shape', None)
    assert files[0].read_bytes() == original_bytes, 'thumbnail altered source'
    assert lib.hdrer_raw_preview_v1(bytes(files[0]),bytes(thumbnail))!=0, 'thumbnail overwritten'

    lib.hdrer_editor_v1.argtypes = [C.c_char_p]*3 + [C.c_int]*3
    raw_edit = root/'raw-edit.png'
    assert lib.hdrer_editor_v1(bytes(files[0]),bytes(raw_edit),b'1 0 0 0 0 0 0 0',2,0,0)==0
    result = cv2.imread(str(raw_edit),cv2.IMREAD_UNCHANGED)
    assert result.shape == (480,640,3) and result.dtype == np.uint16
    assert files[0].read_bytes()==original_bytes
    dark = root/'dark-input.png'
    assert lib.hdrer_editor_v1(bytes(files[0]),bytes(dark),b'input 0 0 0 0 0 0 | 1 -1 0 0 0 0 0 0',2,0,0)==0
    assert 0 < cv2.imread(str(dark),cv2.IMREAD_UNCHANGED).mean() < result.mean()
    assert files[0].read_bytes()==original_bytes
    project = root/'hdr'
    def run(p, stage):
        result = lib.hdrer_project_run(bytes(p), stage, None, None)
        assert result == 0, (p, stage, result)

    assert lib.hdrer_project_create(bytes(project), paths, 3, 2) == 0, 'DNG import'
    # Existing ABI still owns independent snapshots. New app opt-in only
    # shares its own frozen source batch, not arbitrary external input files.
    assert not os.path.samefile(files[0], project/'input/0')
    workspace = root/'workspace'
    staging = workspace/'.creating-test'
    staging.mkdir(parents=True)
    sources = []
    for i, f in enumerate(files):
        source = workspace/'sources-test'/str(i)/f.name
        source.parent.mkdir(parents=True)
        source.write_bytes(f.read_bytes())
        sources.append(source)
    shared_paths = (C.c_char_p*3)(*(bytes(f) for f in sources))
    lib.hdrer_project_create_shared_v1.argtypes = [
        C.c_char_p, C.POINTER(C.c_char_p), C.c_size_t, C.POINTER(C.c_uint32),
        C.c_size_t, C.c_int, C.c_int, C.c_double, C.c_int, C.c_void_p, C.c_void_p]
    group = (C.c_uint32*1)(3)
    bad_shared = staging/'external'
    assert lib.hdrer_project_create_shared_v1(bytes(bad_shared),paths,3,group,1,2,-1,0,-1,None,None)!=0
    assert not bad_shared.exists()
    shared = staging/'shared'
    assert lib.hdrer_project_create_shared_v1(bytes(shared),shared_paths,3,group,1,2,-1,0,-1,None,None)==0
    shared = shared.rename(workspace/'project-shared')
    for i, source in enumerate(sources):
        assert os.path.samefile(source, shared/'input'/str(i))
    lib.hdrer_storage_usage_v1.argtypes = [C.c_char_p, C.POINTER(C.c_uint64)]
    usage = (C.c_uint64*5)()
    assert lib.hdrer_storage_usage_v1(bytes(workspace),usage)==0
    assert usage[1] == sum(f.stat().st_blocks*512 for f in sources)
    assert usage[2] == 0, 'shared input blocks counted twice'
    callback = C.CFUNCTYPE(C.c_int, C.c_void_p, C.c_uint32, C.c_uint32)
    cancel = callback(lambda ctx, done, total: int(done > 0))
    assert lib.hdrer_project_run(bytes(project), 0, cancel, None) != 0
    assert not (project/'register').exists() and not (project/'pending-register').exists()
    for stage in range(5):
        run(project, stage)
    completed = C.c_uint32()
    assert lib.hdrer_project_completed(bytes(project), C.byref(completed)) == 0
    assert completed.value == 5
    # Simulate an existing v1 RAW project with a completed render. Its legacy
    # profile contains four WB coefficients between the format and matrix.
    profile_file = project/'raw-profile.txt'
    wb_file = project/'raw-wb.txt'
    key_v2 = profile_file.read_text()
    wb_v2 = wb_file.read_text()
    prefix, *matrix = key_v2.rsplit(' ', 12)
    legacy = prefix.replace('BAYER2 ', 'BAYER1 ', 1)+' 2 1 1.5 1 '+' '.join(matrix)
    profile_file.write_text(legacy)
    wb_file.unlink()
    info = PhotoInfo()
    lib.hdrer_project_source_info_v1.argtypes = [C.c_char_p, C.c_uint32, C.POINTER(PhotoInfo)]
    assert lib.hdrer_project_source_info_v1(bytes(project), 0, C.byref(info)) == 0
    assert profile_file.read_text() == legacy and not wb_file.exists()
    project_config = (project/'project.txt').read_bytes()
    old_render = (project/'master/panorama.hdr').read_bytes()
    frozen = project/'input/0'
    original = frozen.read_bytes()
    frozen.write_bytes(original[:-1]+bytes([original[-1]^1]))
    assert lib.hdrer_project_completed(bytes(project), C.byref(completed)) != 0
    assert profile_file.read_text() == legacy and not wb_file.exists()
    frozen.write_bytes(original)
    # Reject corruption to the profile's matrix, even when CRCs match.
    profile_file.write_text(legacy.rsplit(' ', 1)[0]+' 100')
    assert lib.hdrer_project_completed(bytes(project), C.byref(completed)) != 0
    assert not wb_file.exists()
    profile_file.write_text(legacy)
    assert lib.hdrer_project_completed(bytes(project), C.byref(completed)) == 0
    assert completed.value == 5
    assert profile_file.read_text() == key_v2
    assert wb_file.read_text() == wb_v2
    assert (project/'project.txt').read_bytes() == project_config
    assert (project/'master/panorama.hdr').read_bytes() == old_render
    assert frozen.read_bytes() == original
    # Read-only original info must not silently repair/rewrite checksum or WB.
    crc_file = project/'raw-crc-0'
    crc = crc_file.read_text()
    assert lib.hdrer_project_source_info_v1(bytes(project), 0, C.byref(info)) == 0
    assert profile_file.read_text() == key_v2 and wb_file.read_text() == wb_v2
    frozen.write_bytes(original[:-1]+bytes([original[-1]^1]))
    assert lib.hdrer_project_source_info_v1(bytes(project), 0, C.byref(info)) != 0
    assert crc_file.read_text() == crc
    frozen.write_bytes(original)
    assert (project/'master/panorama.hdr').stat().st_size > 100
    data = np.fromfile(project/'merge/hdr.f32', np.float32).reshape(480,640,3)
    valid = np.fromfile(project/'merge/mask.u8', np.uint8).reshape(480,640)
    clipped = np.fromfile(project/'merge/clipped.u8', np.uint8).reshape(480,640)
    assert valid[110,110] and valid[210,110] and clipped[210,110]
    assert data[210,110].max() > 0, 'Clipped highlights must retain measured brightness'
    assert np.isfinite(data).all() and data[110,110].min()>1
    np.testing.assert_allclose(data[110,110]/data[280,110],1200/501,rtol=.001)
    assert np.all(data[370,110]>data[280,110])
    # Shared completed cache data survives unlinking the original project.
    cache_file = project/'register/0/linear.f32'
    cache_link = shared/'register/0/linear.f32'
    cache_link.parent.mkdir(parents=True)
    assert lib.hdrer_storage_clone_v1(bytes(cache_file),bytes(cache_link))==0
    assert os.path.samefile(cache_file, cache_link)
    cache_size = cache_file.stat().st_size
    master_before = (project/'master/panorama.hdr').read_bytes()
    preview_before = (project/'preview/preview.png').read_bytes()
    assert lib.hdrer_storage_usage_v1(bytes(project),usage)==0
    cache_before = usage[3]
    assert lib.hdrer_project_compact_v1(bytes(project))==0
    assert lib.hdrer_project_completed(bytes(project),C.byref(completed))==0 and completed.value==5
    assert not cache_file.exists() and cache_link.stat().st_size==cache_size
    assert (project/'master/panorama.hdr').read_bytes()==master_before
    assert (project/'preview/preview.png').read_bytes()==preview_before
    assert frozen.read_bytes()==original
    assert lib.hdrer_storage_usage_v1(bytes(project),usage)==0 and usage[3]<cache_before
    # Preview regeneration needs only radiance + geometry. Rerunning merge
    # after cache compaction must regenerate alignment instead of failing.
    assert lib.hdrer_project_reset(bytes(project),4)==0
    run(project,4)
    assert lib.hdrer_project_reset(bytes(project),2)==0
    assert lib.hdrer_project_completed(bytes(project),C.byref(completed))==0 and completed.value==0
    for stage in range(5):
        run(project,stage)
    np.testing.assert_allclose(np.fromfile(project/'merge/hdr.f32',np.float32).reshape(data.shape),data,rtol=1e-5)
    original = (project/'master/panorama.hdr').read_bytes()
    assert lib.hdrer_project_reset(bytes(project),2)==0
    (project/'edits.v1').write_text('3\n' + '1 0 0 0 0 0\n'*3)
    for stage in range(2,5):
        run(project, stage)
    edited = np.fromfile(project/'merge/hdr.f32', np.float32).reshape(data.shape)
    np.testing.assert_allclose(edited,data*2,rtol=1e-5)
    assert (project/'master/panorama.hdr').read_bytes()!=original
    np.testing.assert_array_equal(valid.ravel(),np.fromfile(project/'merge/mask.u8',np.uint8))
    assert lib.hdrer_project_reset(bytes(project),2)==0
    (project/'quality.v1').write_text('1 0 0')
    (project/'brackets.v2').write_text('1 1\n1 1.5 0 1\n')
    run(project,2)
    assert (project/'merge/motion.txt').is_file()
    assert lib.hdrer_project_reset(bytes(project),2)==0
    (project/'brackets.v2').write_text('1 0\n1 1 1 2\n')
    run(project,2)
    assert not (project/'merge/motion.txt').exists()
    np.testing.assert_array_equal(valid.ravel(),np.fromfile(project/'merge/mask.u8',np.uint8))
    other = [root/'b1.dng', root/'b2.dng']
    for f, ev in zip(other, [1,2]):
        dng(f, ev, shift=-192)
    panorama = root/'panorama'
    sources = (C.c_char_p*4)(*(bytes(f) for f in files[:2]+other))
    groups = (C.c_uint32*2)(2,2)
    assert lib.hdrer_project_create_grouped(bytes(panorama),sources,4,groups,2,2)==0
    for stage in range(5):
        run(panorama, stage)
    assert int((panorama/'merge/size.txt').read_text().split()[0]) > 800
    assert (panorama/'merge/raw-stats-1.txt').is_file()
    composite=root/'composite'
    assert lib.hdrer_project_create_grouped(bytes(composite),sources,4,groups,2,6)==0
    (composite/'composites.v1').write_text('2 0\n0 1 3\n0 1 7\n')
    for stage in range(5):
        run(composite,stage)
    assert (composite/'master/panorama.png').is_file()
    assert not (composite/'master/panorama.hdr').exists()
    direct = root/'single-raw'
    singles = (C.c_char_p*2)(bytes(files[0]),bytes(other[0]))
    assert lib.hdrer_project_create_grouped(bytes(direct),singles,2,(C.c_uint32*2)(1,1),2,4)==0
    for stage in range(5):
        run(direct, stage)
    assert (direct/'master/panorama.png').is_file()
    assert not (direct/'master/panorama.hdr').exists()
    # Mixed ISO RAW brackets are valid; project times are ISO-normalized.
    dng(files[0], 1, iso=200)
    mixed = root/'mixed-iso'
    assert lib.hdrer_project_create(bytes(mixed),paths,3,2) == 0
    bad = root/'bad'
    files[0].write_bytes(b'not a DNG')
    assert lib.hdrer_project_create(bytes(bad),paths,3,2) != 0 and not bad.exists()
    stack = root/'stack'
    for f in files:
        dng(f, 1, flip=6)
    assert lib.hdrer_project_create_stack(bytes(stack),paths,3,10) == 0
    for stage in range(5):
        run(stack, stage)
    assert (stack/'register/size.txt').read_text().startswith('480 640 ')
    assert (stack/'master/stack.png').is_file()


if __name__ == '__main__':
    with TemporaryDirectory() as directory:
        test(C.CDLL(sys.argv[1]), Path(directory))
    print('RAW project checks passed')
