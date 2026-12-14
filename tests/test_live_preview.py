import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import cv2 as cv
import numpy as np
import live_preview


class LivePreviewTests(unittest.TestCase):
    def test_partial_preview_never_exposes_unfinished_rows(self):
        image=np.full((1000,2000,3),20.,np.float32)
        mask=np.ones(image.shape[:2],bool)
        image[400:]=np.nan
        snapshot=live_preview.sample(image,mask,rows=400,linear=True)
        self.assertLessEqual(max(snapshot.shape[:2]),720)
        self.assertTrue(snapshot[:100].any())
        self.assertFalse(snapshot[134:].any())
        self.assertTrue(np.isnan(image[400:]).all())

    def test_snapshots_are_bounded_and_comparison_is_labeled(self):
        im=np.full((80,120,3),100,np.uint8)
        with tempfile.TemporaryDirectory() as tmp,patch.dict(os.environ,{"HDRER_LIVE_PREVIEW_DIR":tmp}):
            for i in range(7):
                live_preview.publish(im,"Aligned frame",str(i),reference=im,force=True)
            root=Path(tmp)
            data=json.loads((root/"current.json").read_text())
            self.assertTrue(data["comparison"])
            self.assertEqual(data["detail"],"6")
            self.assertEqual(len(list(root.glob("live-*.jpg"))),4)
            result=cv.imread(str(root/data["file"]))
            self.assertEqual(result.shape,(80,244,3))
            self.assertFalse(list(root.glob("*.tmp*")))

    def test_preview_failure_is_nonfatal(self):
        with tempfile.TemporaryDirectory() as tmp,patch.dict(os.environ,{"HDRER_LIVE_PREVIEW_DIR":tmp}):
            with patch("live_preview.cv.imwrite",return_value=False):
                live_preview.publish(np.zeros((8,8,3),np.uint8),"Frame",force=True)
            self.assertFalse((Path(tmp)/"current.json").exists())

if __name__=="__main__":unittest.main()
