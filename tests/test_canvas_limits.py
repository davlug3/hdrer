import os
import unittest
from unittest.mock import patch
import numpy as np
import canvas_limits


class CanvasLimitTests(unittest.TestCase):
    def test_strict_error_identifies_dimensions_and_limit(self):
        features=[(None,None,None,(10000,10000))]*2
        transforms=[np.eye(3),np.array([[1.,0,9000],[0,1,0],[0,0,1]])]
        with patch.dict(os.environ,{"HDRER_FIT_OUTPUT":"0"}):
            with self.assertRaisesRegex(ValueError,r"19,000.*10,000.*190.0 MP.*100 MP"):
                canvas_limits.prepare_planar(features,transforms,100,"Panorama")

    def test_explicit_fit_preserves_relative_geometry(self):
        features=[(None,None,None,(10000,10000))]*2
        transforms=[np.eye(3),np.array([[1.,0,9000],[0,1,0],[0,0,1]])]
        with patch.dict(os.environ,{"HDRER_FIT_OUTPUT":"1"}):
            fitted,_,_,_,w,h=canvas_limits.prepare_planar(features,transforms,100,"Panorama")
        self.assertLessEqual(w*h,100_000_000)
        self.assertAlmostEqual(fitted[1][0,2]/fitted[0][0,0],9000)
        self.assertLess(fitted[0][0,0],1)

    def test_fit_does_not_resize_canvas_within_limit(self):
        transforms=[np.eye(3)]
        features=[(None,None,None,(300,200))]
        with patch.dict(os.environ,{"HDRER_FIT_OUTPUT":"1"}):
            fitted,_,_,_,w,h=canvas_limits.prepare_planar(features,transforms,200,"Panorama")
        self.assertEqual((w,h),(300,200))
        np.testing.assert_array_equal(fitted[0],transforms[0])


if __name__=="__main__":unittest.main()
