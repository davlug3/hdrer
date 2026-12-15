import os
import unittest
from unittest.mock import patch
from stage_tracker import Tracker


class StageTrackerTests(unittest.TestCase):
    def test_hdr_hierarchy_and_transition(self):
        with patch.dict(os.environ,{"HDRER_TASK":"render","HDRER_WORKFLOW":"hdr_stitch","HDRER_MODE":"jpeg"}):
            t=Tracker()
            first=t.describe(["Inspect source photos"],"Starting")
            self.assertEqual(first["current"],1)
            self.assertEqual(first["total"],6)
            v=t.describe(["Angle 2 of 6","Align exposure frames","Frame 3 of 4"],"Warp")
            self.assertEqual(v["current"],2)
            self.assertEqual(v["stages"][0]["state"],"complete")
            self.assertEqual(v["angle"]["completed"],1)
            self.assertEqual(v["frame"]["current"],3)
            self.assertEqual(v["current_step"],3)
            self.assertEqual(v["steps"][2]["state"],"active")
            v=t.describe(["Angle 2 of 6","Merge scene-linear HDR"],"Reconstruct")
            self.assertEqual(v["steps"][2]["state"],"complete")
            self.assertIsNone(v["frame"])
            v=t.describe(["Solve panorama geometry"],"Starting")
            self.assertEqual(v["current"],3)
            self.assertIsNone(v["angle"])

    def test_checkpoint_reuse_and_retry(self):
        with patch.dict(os.environ,{"HDRER_TASK":"render","HDRER_WORKFLOW":"hdr_stitch","HDRER_MODE":"jpeg"}):
            t=Tracker()
            t.describe(["Angle 1 of 6"],"Starting")
            v=t.describe(["Angle 1 of 6"],"Reuse completed checkpoint")
            self.assertTrue(v["angle"]["reused"])
            self.assertEqual(v["steps"][0]["state"],"reused")
            v=t.describe(["Angle 1 of 6","Save angle and extract panorama features"],"Starting")
            self.assertEqual(v["steps"][-1]["state"],"active")
            self.assertEqual(v["steps"][0]["state"],"reused")
            t.restart()
            v=t.describe(["Inspect source photos"],"Starting")
            self.assertEqual(v["attempt"],2)
            self.assertEqual(v["stages"][1]["state"],"pending")

    def test_export_copy_skips_transform(self):
        with patch.dict(os.environ,{"HDRER_TASK":"export"}):
            t=Tracker()
            t.describe(["Read master image"],"Starting")
            v=t.describe(["Copy HDR master"],"Starting")
            self.assertEqual(v["current"],3)
            self.assertEqual(v["stages"][1]["state"],"skipped")

    def test_single_stack_skips_geometry_and_blend(self):
        with patch.dict(os.environ,{"HDRER_TASK":"render","HDRER_WORKFLOW":"stack_merge","HDRER_MODE":"jpeg"}):
            t=Tracker()
            t.describe(["Angle 1 of 1","Merge repeated observations"],"Starting")
            v=t.describe(["Crop and encode SDR result"],"Starting")
            self.assertEqual(v["stages"][2]["state"],"skipped")
            self.assertEqual(v["stages"][3]["state"],"skipped")


if __name__=="__main__":unittest.main()
