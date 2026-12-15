import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import cv2 as cv
import numpy as np
import diagnostics
import radiance


class DiagnosticTests(unittest.TestCase):
    def test_native_crop_preserves_source_pixels(self):
        rng=np.random.default_rng(5)
        source=rng.integers(0,256,(600,700,3),np.uint8)
        with tempfile.TemporaryDirectory() as tmp:
            capture=diagnostics.Capture(tmp)
            capture.capture("reference","Original reference",source)
            manifest=json.loads((Path(tmp)/"manifest.json").read_text())
            stage=manifest["stages"][0]
            self.assertEqual(len(stage["regions"]),9)
            for entry in stage["regions"].values():
                y,x,h,w=entry["bounds"]
                np.testing.assert_array_equal(cv.imread(str(Path(tmp)/entry["file"])),source[y:y+h,x:x+w])
            self.assertEqual(manifest["bytes"],sum(p.stat().st_size for p in Path(tmp).glob("*.png")))

    def test_response_comparison_keeps_render_unchanged(self):
        times=np.array([.5,1.],np.float32)
        a=np.full((24,32,3),64,np.uint8)
        b=np.full_like(a,128)
        valid=np.ones(a.shape[:2],bool)
        aligned=[(0,a,valid,{}),(1,b,valid,{})]
        crf=np.repeat(np.maximum(np.arange(256,dtype=np.float32),1)[:,None,None],3,axis=2)/255
        hdr,mask,_=radiance.merge(aligned,times,crf,0)
        original=hdr.copy()
        with tempfile.TemporaryDirectory() as tmp:
            capture=diagnostics.Capture(tmp)
            capture.compare_response(aligned,times,crf,0,hdr,mask)
            data=json.loads((Path(tmp)/"manifest.json").read_text())
            self.assertEqual({s["id"] for s in data["stages"]},{"merged","srgb"})
            self.assertEqual(len(data["curves"]["calibrated"]),256)
            self.assertAlmostEqual(float(data["curves"]["srgb"][128][0]),float(crf[128,0,0]),places=5)
        np.testing.assert_array_equal(hdr,original)
        np.testing.assert_array_equal(a,np.full_like(a,64))

    def test_budget_omits_images_without_failing_render(self):
        with tempfile.TemporaryDirectory() as tmp,patch.object(diagnostics,"LIMIT",16):
            capture=diagnostics.Capture(tmp)
            capture.capture("reference","Original reference",np.ones((32,32,3),np.uint8))
            data=json.loads((Path(tmp)/"manifest.json").read_text())
            self.assertTrue(data["warnings"])
            self.assertEqual(data["bytes"],0)
            self.assertFalse(list(Path(tmp).glob("*.png")))


if __name__=="__main__":unittest.main()
