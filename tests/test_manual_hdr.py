import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import cv2 as cv
import numpy as np

import manual_hdr
import manual_state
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
            # Rerun the merge with a different response without repeating
            # registration or calibration. Downstream files must be invalid.
            reg=out/"manual/register/0/image-0.npy"
            response=out/"manual/calibrate/response.npy"
            originals=(reg.read_bytes(),response.read_bytes())
            manual_state.invalidate(out,"merge")
            self.assertEqual(manual_state.completed(out),["register","calibrate"])
            self.assertFalse((out/"panorama.hdr").exists())
            self.assertFalse((out/"preview.png").exists())
            self.assertFalse((out/"report.json").exists())
            config=manual_hdr.read(out/"manual-config.json")
            config["response_method"]="srgb"
            manual_hdr.write(out/"manual-config.json",config)
            for stage in manual_hdr.STAGES[2:]:
                manual_hdr.run(project,out,stage)
            self.assertEqual((reg.read_bytes(),response.read_bytes()),originals)
            self.assertEqual(manual_state.completed(out),list(manual_hdr.STAGES))
            self.assertEqual(manual_hdr.read(out/"report.json")["response_method"],"srgb")
            self.assertFalse(np.allclose(rgbe.read(out/"panorama.hdr"),master))
            # A preview-only rerun must not remove or rewrite the HDR master.
            master_bytes=(out/"panorama.hdr").read_bytes()
            manual_state.invalidate(out,"preview")
            self.assertEqual(manual_state.completed(out),list(manual_hdr.STAGES[:-1]))
            self.assertEqual((out/"panorama.hdr").read_bytes(),master_bytes)
            manual_hdr.run(project,out,"preview")
            self.assertEqual((out/"panorama.hdr").read_bytes(),master_bytes)



if __name__=="__main__":unittest.main()
