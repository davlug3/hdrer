import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import cv2 as cv
import numpy as np

import auto
import frame_store
import radiance
import registration
import stack_auto
import studio_config


class ResourceTests(unittest.TestCase):
    def test_warp_equivalence_at_strip_boundaries(self):
        rng=np.random.default_rng(2)
        im=rng.integers(0,255,(200,280,3),np.uint8)
        H=np.array([[1.,.012,4.],[.008,1.,-3.],[.00003,0.,1.]])
        expected,valid=registration.warp(im,im,H)
        with tempfile.TemporaryDirectory() as tmp:
            store=frame_store.Store(tmp,budget=1024*1024)
            out,mask=store.warp(store.put(im),im,H)
            self.assertIsInstance(out,np.memmap)
            np.testing.assert_array_equal(mask,valid)
            self.assertLess(np.abs(out.astype(float)-expected).mean(),.05)

    def test_radiance_strip_motion_halo(self):
        rng=np.random.default_rng(3)
        a=rng.integers(30,110,(76,96,3),np.uint8)
        b=a*2;b[30:38,20:40]=20
        mask=np.ones(a.shape[:2],bool)
        aligned=[(0,a,mask,{}),(1,b,mask,{})]
        lut=np.repeat(np.maximum(np.arange(256,dtype=np.float32),1)[:,None,None],3,axis=2)/255
        t=np.array([1.,2.],np.float32)
        expected,expected_mask,stats=radiance.merge(aligned,t,lut,0,strip=76)
        with tempfile.TemporaryDirectory() as tmp:
            store=frame_store.Store(tmp,budget=1024*1024)
            out,valid,report=radiance.merge(aligned,t,lut,0,store=store,strip=7)
            self.assertIsInstance(out,np.memmap)
            np.testing.assert_allclose(out,expected,atol=1e-7)
            np.testing.assert_array_equal(valid,expected_mask)
            self.assertEqual(stats["motion_fraction"],report["motion_fraction"])

    def test_large_aggregate_stack_ignores_output_limit_during_merge(self):
        cv.setNumThreads(2)
        rng=np.random.default_rng(52)
        image=rng.integers(40,200,(240,320,3),np.uint8)
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            paths=[]
            for i in range(4):
                path=root/f"{i}.png"
                cv.imwrite(str(path),np.clip(image.astype(int)+i,0,255).astype(np.uint8))
                paths.append(str(path))
            inv={"images":paths,"metadata":[{"exposure":{}}]*4}
            store=frame_store.Store(root/"work",budget=2*1024*1024)
            # 4 x .0768 MP > 2 x .08 MP, the previous rejection threshold.
            out,target,stats=stack_auto.group_merge(inv,list(range(4)),None,"fast",False,.08,store=store)
            self.assertEqual(out.shape,image.shape)
            self.assertEqual(stats["aligned_frames"],4)
            self.assertEqual(stats["resources"]["storage"],"disk-backed-frames")
            self.assertIsInstance(out,np.memmap)

    def test_hdr_bracket_above_old_aggregate_limit(self):
        cv.setNumThreads(2)
        rng=np.random.default_rng(7)
        image=rng.integers(35,100,(200,300,3),np.uint8)
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);src=root/"input";src.mkdir()
            paths=[];records=[]
            times=[1.,1.3,1.6,2.]
            for i,t in enumerate(times):
                path=src/f"{i}.png"
                cv.imwrite(str(path),np.round(image*t).astype(np.uint8))
                paths.append(str(path))
                records.append({"tags":{"Make":"Test","Model":"Camera"},
                    "exposure":{"iso":100,"f_number":4,"shutter_seconds":t}})
            report={"images":paths,"metadata":records,"groups":[list(range(4))],
                    "ambiguous":[],"rejected":[],"warnings":[]}
            lut=np.repeat(np.maximum(np.arange(256,dtype=np.float32),1)[:,None,None],3,axis=2)/255
            with patch("auto.analyze.analyze",return_value=report),patch("auto.radiance.calibrate",return_value=lut):
                result=auto.run(src,root/"master.hdr",root/"report.json",.07)
            self.assertEqual(result["status"],"completed")
            self.assertEqual(result["dimensions"],[300,200])
            self.assertEqual(result["render_groups"][0]["exposure_count"],4)
            self.assertEqual(result["render_groups"][0]["resources"]["storage"],"disk-backed-frames")

    def test_output_default_is_automatic(self):
        self.assertEqual(studio_config.validate_settings({})["mp"],0)
        self.assertEqual(studio_config.validate_settings({"mp":24})["mp"],24)
        with self.assertRaises(ValueError):studio_config.validate_settings({"mp":201})

    def test_prune_keeps_live_buffers(self):
        with tempfile.TemporaryDirectory() as tmp:
            store=frame_store.Store(tmp)
            live=store.put(np.ones((20,30,3),np.uint8))
            unused=store.put(np.zeros((20,30,3),np.uint8))
            path=Path(unused.filename)
            del unused
            self.assertGreater(store.prune([live]),0)
            self.assertFalse(path.exists())
            self.assertTrue(Path(live.filename).exists())
            np.testing.assert_array_equal(live,1)

    def test_memory_and_disk_guards(self):
        self.assertLess(frame_store.strip_rows(6000,budget=16*1024**2),
                        frame_store.strip_rows(6000,budget=512*1024**2))
        with tempfile.TemporaryDirectory() as tmp:
            store=frame_store.Store(tmp)
            with patch("frame_store.shutil.disk_usage",return_value=type("Disk",(),{"free":0})()):
                with self.assertRaisesRegex(ValueError,"Insufficient temporary storage"):
                    store.array((10,10),np.float32)


if __name__=="__main__":unittest.main()
