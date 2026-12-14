import tempfile
import unittest
from pathlib import Path

import cv2 as cv
import numpy as np

import denoise
import stitch_auto
import studio_worker
import workflows


def report(groups,levels):
    return {"groups":groups,"images":[str(i) for i in range(len(levels))],
            "metadata":[{"exposure":{"log2_relative_signal_proxy":x}} for x in levels]}


class WorkflowTests(unittest.TestCase):
    def test_inference(self):
        for groups,levels,expected in (
            ([[0],[1]],[None,None],"photo_stitch"),
            ([[0,1]],[0.,2.],"hdr_merge"),
            ([[0,1],[2,3]],[0.,2.,0.,2.],"hdr_stitch"),
            ([[0,1,2]],[1.,1.,1.1],"stack_merge"),
            ([[0,1]],[None,None],None)):
            self.assertEqual(workflows.infer(report(groups,levels))["workflow"],expected)
        self.assertEqual(workflows.choose("denoise","jpeg",report([[0,1]],[None,None])),"denoise")
        self.assertEqual(workflows.choose("auto","raw",report([],[])),"raw_auto")

    def test_denoise_noise_and_moving_region(self):
        rng=np.random.default_rng(9)
        base=np.full((160,180,3),100,np.float32)
        aligned=[]
        for i in range(8):
            image=np.clip(np.round(base+rng.normal(0,5,base.shape)),0,255).astype(np.uint8)
            if i: image[60:90,60:90]=190
            aligned.append((i,image,np.ones(base.shape[:2],bool),{}))
        result,stats=denoise.merge(aligned,0)
        result=result.astype(float)/257
        region=np.s_[:40,:,:]
        self.assertLess(np.std(result[region]-base[region]),2.6)
        # Moving foreground in other exposures must not replace reference.
        self.assertLess(abs(result[72:78,72:78].mean()-100),3)
        self.assertGreater(stats["mean_effective_weighted_frames"],5)

    def test_rectangular_crop(self):
        mask=np.zeros((80,100),bool)
        mask[10:70,5:95]=True;mask[10:25,5:25]=False
        a,b,c,d=stitch_auto.crop_bounds(mask,True)
        self.assertTrue(mask[b:d,a:c].all())
        self.assertGreater((c-a)*(d-b),4000)

    def test_sdr_stitch_no_metadata(self):
        cv.setNumThreads(2)
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp);src=p/"input";src.mkdir()
            rng=np.random.default_rng(30)
            scene=rng.integers(15,240,(240,560,3),np.uint8)
            cv.imwrite(str(src/"right.png"),scene[:,200:])
            cv.imwrite(str(src/"left.png"),scene[:,:360])
            r=stitch_auto.run(src,p/"master.png",p/"report.json",p/"preview.png",
                              max_mp=1,mode="planar",quality="fast")
            self.assertEqual(r["workflow"],"photo_stitch")
            self.assertGreater(r["dimensions"][0],500)
            self.assertEqual(r["output_coverage"],1.)
            master=cv.imread(str(p/"master.png"),cv.IMREAD_UNCHANGED)
            self.assertEqual(master.dtype,np.uint16)
            studio_worker.export(p/"master.png",p/"export.tiff")
            np.testing.assert_array_equal(cv.imread(str(p/"export.tiff"),cv.IMREAD_UNCHANGED),master)
            with self.assertRaises(ValueError):
                studio_worker.export(p/"master.png",p/"false.hdr")


if __name__=="__main__":unittest.main()
