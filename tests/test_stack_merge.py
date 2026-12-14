import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import cv2 as cv
import numpy as np

import stack_merge
import stack_auto
import stitch_auto
import localwarp
import webui


def stack(images):
    return [(i,im,np.ones(im.shape[:2],bool),{}) for i,im in enumerate(images)]


class StackMergeTests(unittest.TestCase):
    def test_remove_foreground_in_reference(self):
        base=np.full((80,96,3),90,np.uint8)
        images=[base.copy() for _ in range(5)]
        for i,im in enumerate(images):
            im[20:45,5+i*17:20+i*17]=210
        out,stats=stack_merge.merge(stack(images),0,"remove_people")
        self.assertLess(np.abs(stitch_auto.encode(out).astype(float)/257-90).mean(),.5)
        self.assertGreater(stats["reference_outlier_replaced_fraction"],.03)
        self.assertGreater(stats["consensus_fraction"],.9)

    def test_uncertain_and_persistent_foreground(self):
        base=np.full((40,56,3),80,np.uint8)
        other=base.copy();other[10:30,15:35]=200
        out,stats=stack_merge.merge(stack([other,base]),0,"clean_plate")
        np.testing.assert_allclose(out,stitch_auto.linearize(other),atol=1e-6)
        self.assertEqual(stats["uncertain_reference_fallback_fraction"],1.)
        out,_=stack_merge.merge(stack([other]*4),0,"remove_people")
        np.testing.assert_allclose(out,stitch_auto.linearize(other),atol=1e-6)

    def test_invalid_warp_borders_do_not_vote(self):
        ref=np.full((60,80,3),70,np.uint8)
        frames=[ref.copy() for _ in range(4)]
        frames[0][:,:20]=190
        aligned=stack(frames)
        for i in (1,2,3):
            aligned[i][2][:,:20]=False
        out,stats=stack_merge.merge(aligned,0,"auto")
        np.testing.assert_allclose(out[:,:20],stitch_auto.linearize(ref.copy())[:,:20] if False else stitch_auto.linearize(frames[0])[:,:20],atol=1e-6)
        self.assertGreaterEqual(stats["uncertain_reference_fallback_fraction"],.25)

    def test_raw_consensus_uses_linear_data(self):
        base=np.full((40,50,3),12345,np.uint16)
        frames=[base.copy() for _ in range(5)]
        frames[0][10:30,10:30]=50000
        out,_=stack_merge.merge(stack(frames),0,"clean_plate",linear_input=True)
        self.assertEqual(out.dtype,np.float32)
        np.testing.assert_allclose(out[14:26,14:26],12345/65535,atol=1e-6)

    def test_handheld_translated_stack_removal(self):
        cv.setNumThreads(2)
        rng=np.random.default_rng(31)
        base=rng.integers(30,185,(240,320,3),np.uint8)
        with tempfile.TemporaryDirectory() as tmp:
            files=[]
            for i,(dx,dy) in enumerate(((0,0),(5,-4),(-6,3),(3,6),(-4,-5))):
                im=base.copy()
                im[80:115,35+i*45:60+i*45]=245
                M=np.float32([[1,0,dx],[0,1,dy]])
                im=cv.warpAffine(im,M,(320,240),borderMode=cv.BORDER_REFLECT)
                path=Path(tmp)/f"{i}.png";cv.imwrite(str(path),im);files.append(str(path))
            inventory={"images":files,"metadata":[{"exposure":{}} for _ in files]}
            with patch("stack_auto.registration.choose_reference",return_value=0):
                out,target,stats=stack_auto.group_merge(inventory,list(range(5)),None,"best",False,2,"remove_people")
            result=stitch_auto.encode(out).astype(float)/257
            self.assertEqual(stats["aligned_frames"],5)
            self.assertGreater(stats["reference_outlier_replaced_fraction"],.005)
            self.assertLess(np.abs(result[86:109,40:55]-base[86:109,40:55]).mean(),18)
            self.assertTrue(all(r["model"] in ("reference","similarity","homography") for r in stats["registration"]))

    def test_raw_payload_identity(self):
        source=np.random.default_rng(1).integers(0,255,(64,80,3),np.uint8)
        payload=source.astype(np.uint16)*253
        out,mask,info=localwarp.refine(source,source,np.ones(source.shape[:2],bool),payload=payload)
        self.assertEqual(out.dtype,np.uint16)
        np.testing.assert_array_equal(out,payload)

    def test_legacy_and_new_settings(self):
        self.assertEqual(webui.validate_settings({"workflow":"denoise"})["stack_purpose"],"noise_reduce")
        self.assertEqual(webui.validate_settings({"workflow":"denoise"})["workflow"],"stack_merge")
        self.assertEqual(webui.validate_settings({"workflow":"stack_merge","stack_purpose":"remove_people"})["stack_purpose"],"remove_people")
        with self.assertRaises(ValueError):webui.validate_settings({"stack_purpose":"invalid"})


if __name__=="__main__":unittest.main()
