"""Measure cancel-token latency on a real project run (device evidence).

Usage: python3 core/tests/cancel_latency_test.py <libhdrer_core.so>
Creates a RAW project from deterministic synthetic DNGs, starts stage 0
(registration) on a worker thread with a cancel token, cancels from the
main thread, and records wall time from cancel to run return. The token
is checked at engine strip/tile checkpoints; the measured value is
printed (not just asserted) so reports stay honest. Asserts only that
cancellation is prompt (<5 s on this synthetic fixture) and returns
HDRER_CANCELLED without publishing the stage.
"""
import ctypes as C
import importlib.util
import sys
import tempfile
import threading
import time
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "raw_project", Path(__file__).with_name("raw_project.py"))
raw_project = importlib.util.module_from_spec(spec)
spec.loader.exec_module(raw_project)


def main(path):
    lib = C.CDLL(path)
    lib.hdrer_core_abi_version.restype = C.c_uint32
    assert lib.hdrer_core_abi_version() == 2
    lib.hdrer_cancel_token_create.restype = C.c_void_p
    lib.hdrer_cancel_token_create.argtypes = []
    lib.hdrer_cancel_token_cancel.argtypes = [C.c_void_p]
    lib.hdrer_cancel_token_cancelled.restype = C.c_int
    lib.hdrer_cancel_token_cancelled.argtypes = [C.c_void_p]
    lib.hdrer_cancel_token_destroy.argtypes = [C.c_void_p]
    lib.hdrer_project_run_v2.restype = C.c_int
    lib.hdrer_project_run_v2.argtypes = [
        C.c_char_p, C.c_uint32, C.c_void_p, C.c_void_p, C.c_void_p]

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

        token = None
        result = {}

        def worker():
            nonlocal token
            token = lib.hdrer_cancel_token_create()
            assert token
            result["status"] = lib.hdrer_project_run_v2(
                bytes(project), 0, None, None, token)

        thread = threading.Thread(target=worker)
        start = time.perf_counter()
        thread.start()
        # Wait until the worker has created its token, then cancel.
        deadline = start + 10
        while token is None and time.perf_counter() < deadline:
            time.sleep(0.001)
        assert token is not None
        time.sleep(0.2)
        cancel_at = time.perf_counter()
        lib.hdrer_cancel_token_cancel(token)
        thread.join(timeout=30)
        elapsed = time.perf_counter() - cancel_at
        print(f"cancel latency: {elapsed * 1000:.1f} ms, status={result.get('status')}, "
              f"cancelled_flag={lib.hdrer_cancel_token_cancelled(token)}")
        assert not thread.is_alive()
        assert result["status"] == 5, result  # HDRER_CANCELLED
        assert elapsed < 5.0, elapsed
        assert not (project / "register").exists()
        lib.hdrer_cancel_token_destroy(token)
        print("cancel latency test passed")


if __name__ == "__main__":
    main(sys.argv[1])
