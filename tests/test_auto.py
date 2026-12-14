import unittest
import tempfile
from pathlib import Path

import cv2 as cv
import numpy as np

import auto
import hdrer
import radiance
import registration


class AutomaticTests(unittest.TestCase):
    def test_handheld_translation(self):
        rng=np.random.default_rng(42)
        reference=rng.integers(0,256,(320,480,3),dtype=np.uint8)
        M=np.float32([[1,0,9],[0,1,-6]])
        moved=cv.warpAffine(reference,M,(480,320))
        H,warped,mask,info=registration.align(moved,reference)
        H/=H[2,2]
        np.testing.assert_allclose(H[:2,2],[-9,6],atol=1.5)
        self.assertGreater(mask.mean(),.85)
        self.assertLess(info["median_error_proxy_px"],2)

    def test_masked_merge_and_motion(self):
        crf=np.repeat(np.maximum(np.arange(256,dtype=np.float32),1)[:,None,None],
                      3,axis=2)/255
        times=np.array([.02,.08],np.float32)
        scene=np.full((40,60,3),8.,np.float32)
        a,b=[np.round(np.clip(scene*t,0,1)*255).astype(np.uint8) for t in times]
        b[15:25,15:25]=30
        mask=np.ones(scene.shape[:2],bool)
        missing=mask.copy()
        missing[:5]=False
        result,coverage,report=radiance.merge([(0,a,mask,{}),(1,b,missing,{})],times,crf,0)
        self.assertTrue(coverage.all())
        np.testing.assert_allclose(result[20,20],8.,atol=.15)
        np.testing.assert_allclose(result[1,1],8.,atol=.15)
        self.assertGreater(report["motion_fraction"],0.)

    def test_fixed_exposure_policy(self):
        r={"tags":{"Make":"A","Model":"B"},"exposure":{"iso":100,"f_number":4,"shutter_seconds":.01}}
        s={**r,"exposure":{**r["exposure"],"shutter_seconds":.02}}
        np.testing.assert_allclose(auto.exposure_schedule([r,s]),[.01,.02])
        with self.assertRaises(ValueError):
            auto.exposure_schedule([r,{**s,"exposure":{**s["exposure"],"iso":200}}])

    def test_unordered_graph(self):
        rng=np.random.default_rng(18)
        texture=rng.integers(0,256,(300,1050,3),np.uint8)
        views=[texture[:,450:950].copy(),texture[:,:500].copy(),texture[:,225:725].copy()]
        transforms,loops=auto.geometry([hdrer.proxy(im) for im in views])
        expected=[0,-450,-225]
        for H,x in zip(transforms,expected):
            np.testing.assert_allclose(H[:2,2],[x,0],atol=4)

    def test_float_composition_and_preview(self):
        with tempfile.TemporaryDirectory() as tmp:
            files=[]
            for i in range(2):
                f=Path(tmp)/f"{i}.npz"
                np.savez(f,hdr=np.full((40,60,3),9.,np.float32),mask=np.ones((40,60),bool))
                files.append(f)
            transforms=[np.eye(3),np.array([[1.,0,30],[0,1,0],[0,0,1]])]
            result,mask=auto.compose(files,[(None,None,None,(60,40))]*2,transforms,1)
            self.assertEqual(result.shape,(40,90,3))
            self.assertTrue(mask.all())
            np.testing.assert_allclose(result,9.,atol=.001)
            self.assertEqual(auto.tone_map(result,mask).dtype,np.uint16)


if __name__=="__main__":
    unittest.main()
