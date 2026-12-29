import importlib
import os
import tempfile
import unittest
from unittest.mock import patch
import cv2 as cv
import numpy as np
import frame_store
import performance
import radiance
import studio_config


class PerformanceTests(unittest.TestCase):
    def tearDown(self):
        cv.setNumThreads(2)
        importlib.reload(performance)

    def test_profiles(self):
        for profile,expected in (("battery",2),("balanced",4),("high",6),("maximum",8),("adaptive",6)):
            self.assertEqual(performance.plan(profile,count=8,available=4*1024**3,temp=40)["threads"],expected)
        self.assertEqual(performance.plan("adaptive",count=8,available=300*1024**2,temp=40)["threads"],1)
        self.assertEqual(performance.plan("adaptive",count=8,available=4*1024**3,temp=82)["threads"],2)
        self.assertEqual(performance.plan("maximum",count=8,explicit=99)["threads"],8)
        self.assertEqual(studio_config.validate_settings({})["performance"],"adaptive")
        self.assertEqual(studio_config.validate_settings({"performance":"maximum"})["performance"],"maximum")
        with self.assertRaises(ValueError):studio_config.validate_settings({"performance":"unlimited"})

    def test_ordered_pool_restores_opencv_budget(self):
        with patch.dict(os.environ,{"HDRER_PERFORMANCE":"maximum"}),patch("performance.cores",return_value=4):
            config=performance.configure(cv)
            self.assertEqual(list(performance.ordered_map(lambda x:x*x,range(20),3)),[x*x for x in range(20)])
            self.assertEqual(cv.getNumThreads(),config["threads"])
            with self.assertRaises(ZeroDivisionError):
                list(performance.ordered_map(lambda x:1/x,[1,0,2],3))
            self.assertEqual(cv.getNumThreads(),config["threads"])

    def test_hdr_parallel_strips_match_serial(self):
        rng=np.random.default_rng(10)
        a=rng.integers(30,110,(92,120,3),np.uint8)
        b=a*2;b[20:25,40:55]=20
        valid=np.ones(a.shape[:2],bool)
        aligned=[(0,a,valid,{}),(1,b,valid,{})]
        lut=np.repeat(np.maximum(np.arange(256,dtype=np.float32),1)[:,None,None],3,axis=2)/255
        times=np.array([1.,2.],np.float32)
        ref,mask,stats=radiance.merge(aligned,times,lut,0,strip=11)
        with tempfile.TemporaryDirectory() as tmp,patch.dict(os.environ,{"HDRER_PERFORMANCE":"maximum"}),patch("performance.cores",return_value=4),patch("performance.available_memory",return_value=2*1024**3):
            performance.configure(cv)
            store=frame_store.Store(tmp,budget=64*1024**2)
            result,coverage,report=radiance.merge(aligned,times,lut,0,store=store,strip=11)
            self.assertGreater(report["merge_parallel_workers"],1)
            np.testing.assert_array_equal(result,ref)
            np.testing.assert_array_equal(coverage,mask)
            self.assertEqual(report["motion_fraction"],stats["motion_fraction"])


if __name__=="__main__":unittest.main()
