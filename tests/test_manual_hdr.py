import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import cv2 as cv
import numpy as np

import manual_hdr
import rgbe


class ManualHDRTests(unittest.TestCase):
    def test_stage_boundaries(self):
        with tempfile.TemporaryDirectory() as tmp:
            project=Path(tmp)
            src=project/"input";src.mkdir()
            out=project/"attempt";out.mkdir()
            rng=np.random.default_rng(22)
            base=rng.integers(35,110,(80,100,3),np.uint8)
            records=[];images=[]
            for i,t in enumerate((.5,1.)):
                path=src/f"{i}.png"
                self.assertTrue(cv.imwrite(str(path),base*(i+1)))
                images.append(str(path))
                records.append({"sha256":str(i),"tags":{"Make":"Test","Model":"Camera"},
                   "exposure":{"shutter_seconds":t,"iso":100,"f_number":4}})
            report={"images":images,"metadata":records,"groups":[[0,1]],"ambiguous":[],"rejected":[],"warnings":[]}
            manual_hdr.write(out/"manual-config.json",{"workflow":"hdr_merge","settings":{
                "partial":False,"projection":"planar","mp":1,"quality":"fast","crop":True,"diagnostic_angle":0}})
            with self.assertRaisesRegex(ValueError,"Run register first"):
                manual_hdr.run(project,out,"merge")
            crf=np.repeat(np.maximum(np.arange(256,dtype=np.float32),1)[:,None,None],3,axis=2)/255
            with patch("manual_hdr.auto.analyze.analyze",return_value=report),patch(
                "manual_hdr.registration.plan",return_value=(0,{0:(np.eye(3),{}),1:(np.eye(3),{})},[])),patch(
                "manual_hdr.radiance.calibrate",return_value=crf):
                for i,stage in enumerate(manual_hdr.STAGES):
                    manual_hdr.run(project,out,stage)
                    completed=[s for s in manual_hdr.STAGES if (out/"manual"/s/"done.json").is_file()]
                    self.assertEqual(completed,list(manual_hdr.STAGES[:i+1]))
                    self.assertEqual((out/"panorama.hdr").exists(),i>=5)
                    self.assertEqual((out/"preview.png").exists(),i>=6)
                with self.assertRaisesRegex(ValueError,"already completed"):
                    manual_hdr.run(project,out,"register")
            master=rgbe.read(out/"panorama.hdr")
            self.assertEqual(master.shape,base.shape)
            self.assertTrue(np.isfinite(master).all())
            png=cv.imread(str(out/"preview.png"),cv.IMREAD_UNCHANGED)
            self.assertEqual(png.dtype,np.uint16)
            self.assertEqual(png.shape,base.shape)
            self.assertEqual(json.loads((out/"report.json").read_text())["status"],"completed")


if __name__=="__main__":unittest.main()
