"""End-to-end Ultra HDR export: completed RAW project -> format 3 MPF JPEG.

Usage: python3 core/tests/ultra_hdr_export_test.py <libhdrer_core.so>
Verifies the assembled file structure (SOI/EOI, APP2 MPF entries, gain-map
JPEG slice) and that both JPEGs decode. Reader compatibility beyond
structural parsing is not claimed.
"""
import ctypes as C
import importlib.util
import sys
import tempfile
from pathlib import Path

import cv2 as cv
import numpy as np

spec = importlib.util.spec_from_file_location(
    "raw_project", Path(__file__).with_name("raw_project.py"))
raw_project = importlib.util.module_from_spec(spec)
spec.loader.exec_module(raw_project)


def main(path):
    lib = C.CDLL(path)
    lib.hdrer_core_abi_version.restype = C.c_uint32
    assert lib.hdrer_core_abi_version() == 2
    lib.hdrer_project_export_v2.restype = C.c_int
    lib.hdrer_project_export_v2.argtypes = [
        C.c_char_p, C.c_char_p, C.c_int, C.c_int, C.c_int, C.c_int, C.c_int,
        C.c_float, C.c_char_p, C.c_char_p]
    with tempfile.TemporaryDirectory() as folder:
        parent = Path(folder)
        paths = []
        for i, (ev, shift) in enumerate(((1, 0), (2, 3), (4, -2))):
            f = parent / f"{i}.dng"
            raw_project.dng(f, ev, shift=shift)
            paths.append(bytes(f))
        project = parent / "proj"
        arr = (C.c_char_p * 3)(*paths)
        assert lib.hdrer_project_create(bytes(project), arr, 3, 2) == 0
        for stage in range(5):
            assert lib.hdrer_project_run(bytes(project), stage, None, None) == 0, stage
        dest = parent / "ultra.jpg"
        st = lib.hdrer_project_export_v2(
            bytes(project), bytes(dest), 3, 0, 0, 0, 0, 0.0, None, None)
        assert st == 0, st
        data = dest.read_bytes()
        assert data[:2] == b"\xff\xd8" and data[-2:] == b"\xff\xd9"
        mpf = data.find(b"MPF\x00")
        assert mpf > 4 and data[mpf - 4] == 0xFF and data[mpf - 3] == 0xE2
        entries = mpf + 4 + 4 + 4  # id + version + count
        be32 = lambda at: int.from_bytes(data[at:at + 4], "big")
        primary_size = be32(entries + 4)
        gain_size = be32(entries + 16 + 4)
        gain_off = be32(entries + 16 + 8)
        mpf_at = mpf - 4  # APP2 marker position
        gain_at = mpf_at + gain_off
        assert primary_size + gain_size == len(data), (primary_size, gain_size, len(data))
        primary = data[:primary_size]
        gain = data[gain_at:gain_at + gain_size]
        assert gain[:2] == b"\xff\xd8" and gain[-2:] == b"\xff\xd9"
        assert cv.imdecode(np.frombuffer(primary, np.uint8), cv.IMREAD_COLOR) is not None
        assert cv.imdecode(np.frombuffer(gain, np.uint8), cv.IMREAD_GRAYSCALE) is not None
        assert b"hdrgm:gainMapMax" in data and b"hdrgm:Length" in data
        print(f"Ultra HDR export passed: {len(data)} bytes, "
              f"primary {primary_size}, gainmap {gain_size} at +{gain_at}")


if __name__ == "__main__":
    main(sys.argv[1])
