import math
import os
import unittest
from unittest.mock import patch

import focal_calibration as focal
import projection
import rotation_recovery
import studio_config


class FocalCalibrationTests(unittest.TestCase):
    def samples(self,relative=False):
        size=150.
        ratio=.7
        diagonal=math.hypot(3000,4000)
        return [{"distance_mm":z-500 if relative else z+10,
                 "width":3000,"height":4000,"span_px":ratio*diagonal*size/z}
                for z in (500,750,1000,1300)]

    def test_absolute_distances_with_small_origin_offset(self):
        result=focal.fit(150,self.samples())
        self.assertAlmostEqual(result["ratio"],.7,places=10)
        self.assertAlmostEqual(result["offset_mm"],10,places=8)
        self.assertAlmostEqual(result["nearest_distance_mm"],500,places=8)
        self.assertLess(result["rms_mm"],1e-8)

    def test_relative_depth_with_unknown_origin(self):
        result=focal.fit(150,self.samples(True),"relative")
        self.assertAlmostEqual(result["ratio"],.7,places=10)
        self.assertAlmostEqual(result["nearest_distance_mm"],500,places=8)
        self.assertEqual(focal.validate(result),result)

    def test_reject_inconsistent_measurement(self):
        rows=self.samples()
        rows[2]["span_px"]*=1.3
        with self.assertRaises(ValueError):focal.fit(150,rows)
        with self.assertRaises(ValueError):focal.fit(150,self.samples()[:2])
        with self.assertRaises(ValueError):focal.fit(150,self.samples(),"relative")

    def test_motion_warnings_and_roundtrip(self):
        rows=self.samples()
        for row in rows:row["capture_source"]="browser-camera"
        rows[0]["motion"]={"orientation_drift_deg":5.,"rotation_rate_deg_s":12.,"linear_accel_m_s2":None}
        result=focal.fit(150,rows)
        self.assertAlmostEqual(result["ratio"],.7)
        self.assertEqual(len(result["motion_warnings"]),2)
        self.assertEqual(result["samples"][0]["motion"]["orientation_drift_deg"],5.)
        self.assertEqual(focal.validate(result),result)
        rows[0]["capture_source"]="imported"
        with self.assertRaises(ValueError):focal.fit(150,rows)

    def test_reject_mixed_capture_sources(self):
        rows=self.samples()
        rows[0]["capture_source"]="imported"
        rows[1]["capture_source"]="browser-camera"
        with self.assertRaisesRegex(ValueError,"Do not mix"):focal.fit(150,rows)

    def test_manual_equivalent_units(self):
        for data in (
            {"source":"equivalent-mm","value":.7*focal.DIAGONAL_35},
            {"source":"physical-mm","value":4.2,"sensor_diagonal_mm":6},
            {"source":"pixels","value":3500,"width":3000,"height":4000},
        ):
            with self.subTest(data=data):
                self.assertAlmostEqual(focal.validate(data)["ratio"],.7)
        self.assertEqual(studio_config.validate_settings({})["focal"],{"source":"auto"})
        with self.assertRaises(ValueError):focal.validate({"source":"pixels","value":434})

    def test_locked_solver_does_not_reestimate(self):
        with patch.dict(os.environ,{"HDRER_FOCAL_RATIO":".7","HDRER_FOCAL_SOURCE":"measured-target"}),patch("projection._solve") as unconstrained,patch("rotation_recovery.solve",return_value=(None,None,None,None,{})) as fixed:
            projection.solve([None,None],[(3000,4000)]*2,"spherical")
            unconstrained.assert_not_called()
            fixed.assert_called_once_with([None,None],[(3000,4000)]*2,"spherical",False,ratio=.7,locked=True)


if __name__=="__main__":unittest.main()
