import unittest
import cv2 as cv
import numpy as np
import meshwarp


class MeshWarpTests(unittest.TestCase):
    def test_smooth_local_displacement(self):
        cv.setNumThreads(2)
        rng=np.random.default_rng(91)
        target=cv.GaussianBlur(rng.integers(25,230,(320,480,3),np.uint8),(5,5),1.)
        y,x=np.mgrid[:320,:480].astype(np.float32)
        shift=4*np.sin(x*np.pi/480)*np.sin(y*np.pi/320)
        source=cv.remap(target,x-shift,y,cv.INTER_LINEAR,borderMode=cv.BORDER_REFLECT)
        valid=np.ones(target.shape[:2],bool)
        out,mask,info=meshwarp.refine(source,target,valid)
        self.assertEqual(info["mesh_refinement"],"accepted",info)
        self.assertGreater(info["mesh_controls"],4)
        before=np.mean(np.abs(source.astype(float)-target))
        after=np.mean(np.abs(out.astype(float)-target))
        self.assertLess(after,before*.9)
        self.assertGreater(mask.mean(),.96)
        payload=source.astype(np.uint16)*241
        linear,mask,details=meshwarp.refine(source,target,valid,payload=payload)
        self.assertEqual(linear.dtype,np.uint16)
        self.assertGreater(linear.max(),255)
        self.assertEqual(details["mesh_refinement"],"accepted")

    def test_identity_and_blank_preserved(self):
        source=np.full((200,240,3),75,np.uint8)
        valid=np.ones(source.shape[:2],bool)
        out,mask,info=meshwarp.best(source,source,valid)
        np.testing.assert_array_equal(out,source)
        np.testing.assert_array_equal(mask,valid)
        self.assertNotEqual(info["mesh_refinement"],"accepted")

    def test_unrelated_not_warped_by_mesh(self):
        rng=np.random.default_rng(3)
        a=rng.integers(0,255,(280,320,3),np.uint8)
        b=rng.integers(0,255,a.shape,np.uint8)
        out,mask,info=meshwarp.refine(a,b,np.ones(a.shape[:2],bool))
        self.assertNotEqual(info["mesh_refinement"],"accepted")
        np.testing.assert_array_equal(out,a)


if __name__=="__main__":unittest.main()
