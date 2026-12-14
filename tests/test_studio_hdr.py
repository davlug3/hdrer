import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

import studio_hdr


class StudioHDRTests(unittest.TestCase):
    def test_geometry_retry_preserves_checkpoint_and_diagnostics(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            report=root/"report.json"
            output=root/"master.hdr"
            cache=root/"checkpoints"
            argv=["photos","-o",str(output),"--report",str(report),
                  "--projection","spherical","--level","--checkpoint-dir",str(cache)]
            calls=[]
            def fake_render():
                calls.append(sys.argv[1:].copy())
                if len(calls)==1:
                    report.write_text(json.dumps({"status":"failed","error":"Rotational geometry: implausible focal length"}))
                    return 1
                self.assertTrue((root/"geometry-spherical.json").is_file())
                output.write_bytes(b"master")
                report.write_text(json.dumps({"status":"completed","warnings":[],"checkpoint":{"reused_angles":6}}))
                return 0
            original=sys.argv
            with patch("studio_hdr.auto.main",side_effect=fake_render):
                self.assertEqual(studio_hdr.run(argv),0)
            self.assertIs(sys.argv,original)
            self.assertEqual(len(calls),2)
            self.assertEqual(calls[1][calls[1].index("--projection")+1],"planar")
            self.assertNotIn("--level",calls[1])
            self.assertEqual(calls[1][calls[1].index("--checkpoint-dir")+1],str(cache))
            final=json.loads(report.read_text())
            self.assertEqual(final["checkpoint"]["reused_angles"],6)
            self.assertEqual(final["projection_attempts"][0]["status"],"rejected")
            self.assertEqual(final["projection_attempts"][1]["status"],"completed")

    def test_disk_failure_not_retried(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            report=root/"report.json"
            report.write_text(json.dumps({"status":"failed","error":"Insufficient working disk space"}))
            with patch("studio_hdr.auto.main",return_value=1) as main:
                code=studio_hdr.run(["photos","-o",str(root/"master.hdr"),"--report",str(report),"--projection","spherical"])
            self.assertEqual(code,1)
            main.assert_called_once()
            self.assertFalse((root/"geometry-spherical.json").exists())


if __name__=="__main__":
    unittest.main()
