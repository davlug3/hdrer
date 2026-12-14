import tempfile
import unittest
from pathlib import Path

import cv2 as cv
import numpy as np

import localwarp
import raw_auto
import seams


class QualityTests(unittest.TestCase):
    def test_linear_raw_merge(self):
        scene=np.linspace(.2,5,512,dtype=np.float32).reshape(16,32)
        scene=np.repeat(scene[...,None],3,axis=2)
        times=np.array([.05,.15,.4],np.float32)
        aligned=[]
        for i,t in enumerate(times):
            image=np.round(np.clip(scene*t,0,1)*65535).astype(np.uint16)
            aligned.append((i,image,np.ones(scene.shape[:2],bool)))
        hdr,mask,report=raw_auto.merge_linear(aligned,times,1)
        self.assertTrue(mask.all())
        np.testing.assert_allclose(hdr,scene,rtol=.005,atol=.002)
        self.assertGreater(float(hdr.max()),1.)

    def test_local_warp_identity(self):
        image=np.random.default_rng(2).integers(0,256,(100,120,3),np.uint8)
        mask=np.ones(image.shape[:2],bool)
        result,valid,info=localwarp.refine(image,image,mask)
        np.testing.assert_array_equal(result,image)
        self.assertTrue(valid.all())
        self.assertEqual(info["local_refinement"],"not-beneficial")

    def test_graphcut_preserves_float_radiance(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            files=[]
            for i in range(2):
                path=root/f"view{i}.npz"
                im=np.full((80,120,3),3.+i*.1,np.float32)
                np.savez(path,hdr=im,mask=np.ones(im.shape[:2],bool))
                files.append(path)
            transforms=[np.eye(3),np.array([[1.,0,50],[0,1,0],[0,0,1]])]
            result,info=seams.optimize(files,[(None,None,None,(120,80))]*2,transforms,root)
            self.assertEqual(info["mode"],"graph-cut-color-gradient")
            for i,path in enumerate(result):
                with np.load(path) as data:
                    self.assertTrue(data["mask"].any())
                    np.testing.assert_allclose(data["hdr"],3.+i*.1)


if __name__=="__main__":
    unittest.main()
