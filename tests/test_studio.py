import json
from pathlib import Path
import tempfile
import unittest

import cv2 as cv
import numpy as np

import review
import studio_worker
import studio_config


class StudioTests(unittest.TestCase):
    def test_photo_mode_detection(self):
        self.assertIsNone(studio_config.photo_mode([]))
        self.assertEqual(studio_config.photo_mode([Path("A.JPG"),Path("B.png")]),"jpeg")
        self.assertEqual(studio_config.photo_mode([Path("A.DNG"),Path("B.CR3")]),"raw")
        self.assertEqual(studio_config.photo_mode([Path("A.JPG"),Path("A.DNG")]),"mixed")

    def test_review_requires_exact_partition_and_hashes(self):
        def report():
            return {"images":["a","b","c"],"metadata":[{"sha256":str(i),"exposure":{"log2_relative_signal_proxy":float(i)}} for i in range(3)],
                    "groups":[[0,1],[2]],"ambiguous":[{}]}
        r=review.apply(report(),{"hashes":["0","1","2"],"groups":[[0],[1,2]]})
        self.assertEqual(r["groups"],[[0],[1,2]])
        self.assertTrue(r["reviewed_groups"])
        for groups in ([[0,1],[1,2]],[[0],[2]],[[True],[1,2]],[[0,1,2],[]]):
            with self.assertRaises(ValueError):
                review.apply(report(),{"hashes":["0","1","2"],"groups":groups})
        with self.assertRaises(ValueError):
            review.apply(report(),{"hashes":["changed","1","2"],"groups":[[0,1,2]]})

    def test_exports_preserve_master(self):
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp);master=p/"master.hdr"
            image=np.full((32,48,3),4.,np.float32)
            self.assertTrue(cv.imwrite(str(master),image))
            before=master.read_bytes()
            studio_worker.export(master,p/"dark.png",-2)
            studio_worker.export(master,p/"bright.png",2)
            a=cv.imread(str(p/"dark.png"),cv.IMREAD_UNCHANGED)
            b=cv.imread(str(p/"bright.png"),cv.IMREAD_UNCHANGED)
            self.assertEqual(a.dtype,np.uint16)
            self.assertGreater(b.mean(),a.mean())
            self.assertEqual(master.read_bytes(),before)
