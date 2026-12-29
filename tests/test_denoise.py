import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import numpy as np

import denoise


class DenoiseWorkflowTests(unittest.TestCase):
    def test_run_checks_photometric_compatibility_and_completes(self):
        image=np.full((48,64,3),100,np.uint8)
        frames=[image.copy(),image.copy()]
        aligned=[(0,frames[0],np.ones(image.shape[:2],bool),{}),
                 (1,frames[1],np.ones(image.shape[:2],bool),{})]
        inventory={
            "groups":[[0,1]],
            "images":["first.png","second.png"],
            "metadata":[{"exposure":{}},{"exposure":{}}],
            "duplicates":[],
            "rejected":[]
        }
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            output=root/"result.png"
            report=root/"report.json"
            preview=root/"preview.png"
            with patch("denoise.analyze.analyze",return_value=inventory), \
                 patch("denoise.hdrer.read_image",side_effect=frames), \
                 patch("denoise.registration.register",return_value=(0,aligned,[])), \
                 patch("denoise.cv.imwrite",return_value=True):
                result=denoise.run(root,output,report,preview)
            self.assertEqual(result["status"],"completed")
            self.assertEqual(result["aligned_frames"],2)
            self.assertEqual(result["reference"],0)


if __name__=="__main__":
    unittest.main()
