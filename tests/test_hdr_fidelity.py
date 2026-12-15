import unittest
import numpy as np
import radiance
import display_tone
import stitch_auto


class HDRFidelityTests(unittest.TestCase):
    def setUp(self):
        self.crf=np.repeat(np.maximum(np.arange(256,dtype=np.float32),1)[:,None,None],3,axis=2)/255

    def test_clipped_channels_do_not_contaminate_color(self):
        scene=np.tile(np.array([.3,.6,1.4],np.float32),(24,32,1))
        times=np.array([.4,1.],np.float32)
        images=[np.round(np.clip(scene*t,0,1)*255).astype(np.uint8) for t in times]
        mask=np.ones(scene.shape[:2],bool)
        result,valid,report=radiance.merge([(i,im,mask,{}) for i,im in enumerate(images)],times,self.crf,0,strip=8)
        np.testing.assert_allclose(result,scene,atol=.012)
        self.assertTrue(valid.all())
        self.assertEqual(report["no_unclipped_rgb_fraction"],0.)

    def test_missing_rgb_recovery_is_reported(self):
        im=np.full((16,20,3),120,np.uint8);im[...,2]=255
        mask=np.ones(im.shape[:2],bool)
        _,_,report=radiance.merge([(0,im,mask,{})],np.ones(1,np.float32),self.crf,0)
        self.assertEqual(report["no_unclipped_rgb_fraction"],1.)
        self.assertAlmostEqual(report["unrecoverable_channel_fraction"],1/3)

    def test_motion_and_strip_boundaries(self):
        a=np.full((48,40,3),90,np.uint8);b=a.copy()
        b[15:30,12:27]=130
        mask=np.ones(a.shape[:2],bool)
        aligned=[(0,a,mask,{}),(1,b,mask,{})]
        args=(aligned,np.ones(2,np.float32),self.crf,0)
        x,_,r=radiance.merge(*args,strip=8)
        y,_,_=radiance.merge(*args,strip=48)
        np.testing.assert_array_equal(x,y)
        np.testing.assert_allclose(x[20,20],90/255,atol=1e-6)
        self.assertGreater(r["motion_fraction"],0.)

    def test_display_mapping_preserves_gray_and_midtones(self):
        gray=np.tile(np.array([.1,1.,10.],np.float32)[None,:,None],(4,1,3))
        original=gray.copy()
        out=display_tone.encode(gray,1.)
        np.testing.assert_array_equal(out[:,:,0],out[:,:,1])
        np.testing.assert_array_equal(out[:,:,1],out[:,:,2])
        self.assertTrue(29500<out[0,1,0]<31000)
        self.assertTrue(np.all(np.diff(out[0,:,0].astype(int))>0))
        self.assertGreater(display_tone.encode(gray,1.,2).mean(),out.mean())
        np.testing.assert_array_equal(gray,original)

    def test_crop_is_fully_covered_without_resize(self):
        mask=np.zeros((100,200),bool)
        mask[10:90,12:188]=True
        mask[5:10,30:170]=True
        x0,y0,x1,y1=stitch_auto.crop_bounds(mask,True)
        self.assertTrue(mask[y0:y1,x0:x1].all())
        self.assertEqual((x0,y0,x1,y1),(12,10,188,90))


if __name__=="__main__":unittest.main()
