"""Optional offline parity checks. See app/README.md for sample IDs."""
import ctypes as C
import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile
import numpy as np


# SHA-256 maps to the expected decoder family and camera.
SAMPLES = {
    '5922721d13f11795557d97fdeb0a60b900086c402bc82a848ff280d15b99ffd4': ('0', 'Nikon D3S'),
    'db78660d48589130d99e0bc621424851eb0f84df052634fb5bc89c7a02fe7033': ('CR2', 'EOS 20D'),  # raw.pixls.us 1018
    '74abb0a113d075ad9887a058082f40dd2a938c4813a08474d82356f11a027778': ('CR3', 'EOS R6'),  # raw.pixls.us 4659
    '04eacd403d92e0c90da9d91b87615af8eda1afc963350d3ab774557c36763eef': ('ARW', 'DSLR-A200'),  # 2271
    '46044fb6a9c805f2b4915cd4970316b4d04b0566bcf5287afaad3ef648d7a3db': ('ARW', 'ILCE-7SM2'),  # 1080
    'a35ebb2fbec929daa5beb20d1ce5c15a8aac7b1a7a231455387f3df8a7442e07': ('reject', 'ILCE-7S'),  # raw.pixls.us 1582
    '9419d1408ebf850395e5dd563beb96309466546252caf541466034c9cb7e9724': ('RAF', 'X-S10'),  # raw.pixls.us 4190
}


def check(lib, source, decoder, root):
    family, camera = SAMPLES[hashlib.sha256(source.read_bytes()).hexdigest()]
    # Repeat a single original to isolate linear development from scene motion.
    paths = (C.c_char_p*2)(bytes(source), bytes(source))
    dest = root/'capture'
    status = lib.hdrer_project_create_stack(bytes(dest), paths, 2, 10)
    if family == 'reject':
        assert status != 0 and not dest.exists()
        print(camera, 'missing aperture rejected')
        return
    assert status == 0, 'probe'
    assert lib.hdrer_project_run(bytes(dest), 0, None, None) == 0, 'registration'
    ppm = root/'original.ppm'
    subprocess.run([decoder, source, ppm], check=True)
    with ppm.open('rb') as f:
        assert f.readline().strip() == b'P6'
        w, h = map(int, f.readline().split())
        assert f.readline().strip() == b'65535'
        ref = np.memmap(ppm, '>u2', 'r', offset=f.tell(), shape=(h,w,3))
    assert (dest/'register/size.txt').read_text().split()[:2] == [str(w),str(h)]
    profile = (dest/'raw-profile.txt').read_text().split()
    assert profile[4] == family
    assert profile[0] == ('XTRANS1' if family == 'RAF' else 'BAYER1')
    if family == '0':
        assert (w,h) == (4284,2844)
    ref = ref[::8,::8,::-1].astype(np.float32)/65535
    directory = dest/'register/0'
    rgb = np.memmap(directory/'linear.f32', np.float32, 'r', shape=(h,w,3))[::8,::8]
    mask = np.memmap(directory/'mask.u8', np.uint8, 'r', shape=(h,w))[::8,::8]
    good = (mask != 0) & (ref.min(2) > .02) & (ref.max(2) < .8)
    assert good.sum() > 1000
    # Reference scales daylight gains by the smallest coefficient. The new
    # decoder normalizes by the largest to preserve highlight headroom.
    gains = list(map(float, profile[5:9]))
    scale = max(gains)/min(gains)
    if family == '0':
        assert abs(scale - 1.912375/.931348) < .00001
    errors = np.abs(rgb[good]*scale-ref[good])
    print(camera, w, h, 'pixels',good.sum(),'absolute error median/p95',np.percentile(errors,[50,95]))
    assert np.percentile(errors,95) < .002


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as directory:
        check(C.CDLL(sys.argv[1]), Path(sys.argv[2]), sys.argv[3], Path(directory))
