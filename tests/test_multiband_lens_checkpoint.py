import tempfile
import unittest
from pathlib import Path

import numpy as np

import checkpoint
import lens
import multiband


class NewQualityTests(unittest.TestCase):
    def test_single_image_preserves_radiance(self):
        rng=np.random.default_rng(31)
        image=rng.uniform(.1,15,(73,91,3)).astype(np.float32)
        mask=np.ones(image.shape[:2],bool)
        mask[10:20,15:30]=False
        image[~mask]=0
        result,coverage=multiband.blend_patch([(image,mask)],mask.shape,3)
        np.testing.assert_array_equal(coverage,mask)
        np.testing.assert_allclose(result,image,atol=1e-4)

    def test_constant_across_disjoint_and_overlap_masks(self):
        a=np.zeros((80,100),bool);a[:,:65]=True
        b=np.zeros_like(a);b[:,35:]=True
        im=np.full((*a.shape,3),7.,np.float32)
        out,mask=multiband.blend_patch([(im,a),(im,b)],a.shape,4)
        self.assertTrue(mask.all())
        np.testing.assert_allclose(out,7.,atol=1e-4)

    def test_tile_phase_and_coverage(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            files=[]
            for i in range(2):
                y,x=np.mgrid[:155,:185].astype(np.float32)
                hdr=np.repeat((4+np.sin(x/8)+np.cos(y/9)+i*.3)[...,None],3,axis=2)
                f=root/f"source-{i}.npz"
                np.savez(f,hdr=hdr,mask=np.ones(hdr.shape[:2],bool))
                files.append(f)
            features=[(None,None,None,(185,155))]*2
            transforms=[np.eye(3),np.array([[1.,0,90],[0,1,0],[0,0,1]])]
            dirs=[root/"a",root/"b"]
            for d in dirs:d.mkdir()
            a,ma=multiband.compose(files,features,transforms,1,dirs[0],tile=128,levels=3)
            b,mb=multiband.compose(files,features,transforms,1,dirs[1],tile=256,levels=3)
            np.testing.assert_array_equal(ma,mb)
            self.assertTrue(ma.all())
            np.testing.assert_allclose(a,b,atol=2e-4)
            self.assertGreater(float(a.max()),1.)

    def test_identity_lens_profile(self):
        h,w=50,60
        hdr=np.full((h,w,3),5.,np.float32)
        ref=np.full((h,w,3),100,np.uint8)
        profile={"size":[w,h],"K":np.array([[60.,0,30],[0,60.,25],[0,0,1.]]),
                 "distortion":np.zeros(5),"ca":np.zeros(3),"vig":np.zeros(2)}
        out,mask,proxy,info=lens.correct(hdr,np.ones((h,w),bool),ref,profile)
        self.assertGreater(mask.mean(),.9)
        np.testing.assert_allclose(out[mask],5.)
        np.testing.assert_array_equal(proxy[mask],100)
        self.assertEqual(info["model"],"calibrated-brown-conrady")

    def test_checkpoint_roundtrip(self):
        with tempfile.TemporaryDirectory() as tmp:
            hdr=np.full((16,24,3),8.,np.float32)
            mask=np.ones(hdr.shape[:2],bool)
            ref=np.full(hdr.shape,100,np.uint8)
            crf=np.ones((256,1,3),np.float32)
            with checkpoint.session(tmp,"test-key") as root:
                self.assertIsNone(checkpoint.load(root,0,[0,1]))
                checkpoint.save(root,0,[0,1],{"reference":0},hdr,mask,ref,crf)
                a,b,c,d,e=checkpoint.load(root,0,[0,1])
                np.testing.assert_array_equal(a,hdr)
                np.testing.assert_array_equal(b,mask)
                np.testing.assert_array_equal(c,ref)
                np.testing.assert_array_equal(d,crf)
                self.assertEqual(e["reference"],0)
                with self.assertRaises(ValueError):
                    checkpoint.load(root,0,[0,2])


if __name__=="__main__":
    unittest.main()
