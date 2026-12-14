import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import cv2 as cv
import numpy as np

import denoise
import stack_auto
import workflows


class StackTests(unittest.TestCase):
    def test_linear_raw_average_and_motion(self):
        rng=np.random.default_rng(8)
        base=np.full((96,128,3),4500,np.float32)
        aligned=[]
        for i in range(8):
            im=np.round(base+rng.normal(0,160,base.shape)).astype(np.uint16)
            if i:im[40:65,40:65]=18000
            aligned.append((i,im,np.ones(base.shape[:2],bool),{}))
        out,stats=denoise.merge(aligned,0,linear_input=True,linear_output=True)
        self.assertEqual(out.dtype,np.float32)
        result=out*65535
        self.assertLess(np.std(result[:25]-base[:25]),85)
        self.assertLess(abs(result[48:56,48:56].mean()-4500),120)
        self.assertGreater(stats["mean_effective_weighted_frames"],5)

    def test_multiple_angle_stacks(self):
        cv.setNumThreads(2)
        rng=np.random.default_rng(13)
        scene=rng.integers(30,220,(240,580,3),np.uint8)
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);src=root/"input";src.mkdir()
            for g,x in enumerate((0,220)):
                for i in range(3):
                    view=np.clip(np.round(scene[:,x:x+360].astype(float)+rng.normal(0,3,(240,360,3))),0,255).astype(np.uint8)
                    cv.imwrite(str(src/f"angle{g}-{i}.png"),view)
            r=stack_auto.run(src,root/"master.png",root/"report.json",root/"preview.png",
                             max_mp=1,quality="fast")
            self.assertEqual(len(r["groups"]),2)
            self.assertTrue(all(g["aligned_frames"]==3 for g in r["groups"]))
            self.assertGreater(r["dimensions"][0],500)
            self.assertEqual(r["output_coverage"],1.)
            self.assertEqual(cv.imread(str(root/"master.png"),cv.IMREAD_UNCHANGED).dtype,np.uint16)

    def test_raw_pipeline_with_mock_decoder(self):
        cv.setNumThreads(2)
        rng=np.random.default_rng(24)
        base=rng.integers(5000,38000,(200,280,3),np.uint16)
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);src=root/"input";src.mkdir()
            records=[];images={}
            for i in range(3):
                p=src/f"{i}.dng";p.write_bytes(bytes([i]))
                images[str(p)]=np.clip(base.astype(np.int32)+rng.integers(-150,151,base.shape),0,65535).astype(np.uint16)
                records.append({"path":str(p),"sha256":str(i),"tags":{"Make":"Test","Model":"Camera"},
                    "exposure":{"shutter_seconds":.1,"iso":100,"f_number":4,"log2_relative_signal_proxy":-7.3}})
            # Mock only native RAW decoding and the RAW-file inventory; grouping,
            # registration, float averaging, crop and encoding execute normally.
            original=stack_auto.metadata.inventory
            with patch("stack_auto.metadata.inventory",side_effect=lambda p:(records,[]) if Path(p[0]).suffix==".dng" else original(p)),patch("stack_auto.raw_auto.decode",side_effect=lambda p,*a:images[str(p)]):
                r=stack_auto.run(src,root/"master.png",root/"report.json",root/"preview.png",max_mp=1,
                                 input_type="raw",quality="fast",decoder="mock")
            self.assertEqual(r["input_type"],"raw")
            self.assertEqual(r["groups"][0]["aligned_frames"],3)
            self.assertEqual(r["dimensions"],[280,200])

    def test_multi_angle_auto_inference(self):
        r={"images":["a","b","c"],"groups":[[0,1],[2]],
           "metadata":[{"exposure":{"log2_relative_signal_proxy":x}} for x in (1,1,2)]}
        self.assertEqual(workflows.infer(r)["workflow"],"stack_merge")
        self.assertEqual(workflows.choose("denoise","raw",r),"denoise")
        self.assertEqual(workflows.choose("denoise","jpeg",r),"denoise")
        with self.assertRaises(ValueError):
            stack_auto.check_exposures([{"exposure":{"log2_relative_signal_proxy":x}} for x in (0,1)])


if __name__=="__main__":unittest.main()
