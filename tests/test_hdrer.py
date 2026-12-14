import tempfile
import unittest
from pathlib import Path

import cv2 as cv
import numpy as np

import hdrer


class Regression(unittest.TestCase):
    def test_bracket_validation(self):
        paths, times = hdrer.bracket(["long", "short"], [0.2, 0.01])
        self.assertEqual(paths, ["short", "long"])
        np.testing.assert_allclose(times, [0.01, 0.2])
        for times in ([1, 1], [0, 1], [float("nan"), 1]):
            with self.assertRaises(ValueError):
                hdrer.bracket(["a", "b"], times)

    def test_hdr_merge_preserves_values_above_one(self):
        times = np.array([0.01, 0.04, 0.16], np.float32)
        scene = np.linspace(0.5, 20, 256, dtype=np.float32)
        scene = np.broadcast_to(scene[None, :, None], (32, 256, 3))
        ims = [np.round(np.clip(scene * t, 0, 1) * 255).astype(np.uint8)
               for t in times]
        crf = np.repeat(np.maximum(np.arange(256, dtype=np.float32), 1)[:, None, None],
                        3, axis=2) / 255
        hdr = hdrer.merge(ims, times, crf)
        self.assertGreater(float(hdr.max()), 10)
        np.testing.assert_allclose(hdr[:, 32:-32], scene[:, 32:-32], rtol=.08, atol=.1)

    def test_geometry(self):
        H = np.array([[1., 0., 100.], [0., 1., -25.], [0., 0., 1.]])
        lo, hi = hdrer.bounds(H, (400, 300))
        np.testing.assert_array_equal(lo, [100, -25])
        np.testing.assert_array_equal(hi, [500, 275])
        bad = np.array([[1., 0., 0.], [0., 1., 0.], [-.01, 0., 1.]])
        with self.assertRaises(ValueError):
            hdrer.bounds(bad, (400, 300))

    def test_hdr_round_trip(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "test.hdr"
            radiance = np.full((16, 16, 3), 7.5, np.float32)
            hdrer.output(path, radiance, True)
            decoded = cv.imread(str(path), cv.IMREAD_UNCHANGED)
            self.assertEqual(decoded.dtype, np.float32)
            np.testing.assert_allclose(decoded, radiance, rtol=.02)
            with self.assertRaises(ValueError):
                hdrer.output(path, radiance, True)

    def test_feature_translation(self):
        rng = np.random.default_rng(42)
        texture = rng.integers(0, 256, (360, 720, 3), np.uint8)
        left = texture[:, :500].copy()
        right = texture[:, 220:].copy()
        H = hdrer.relative(hdrer.proxy(left), hdrer.proxy(right))
        H /= H[2, 2]
        np.testing.assert_allclose(H[:2, 2], [220, 0], atol=2)


if __name__ == "__main__":
    unittest.main()
