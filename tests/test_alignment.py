import unittest
from unittest.mock import patch

import cv2 as cv
import numpy as np

import registration


class BestEffortAlignmentTests(unittest.TestCase):
    def setUp(self):
        cv.setNumThreads(2)
        rng=np.random.default_rng(74)
        noise=rng.integers(35,220,(280,420,3),np.uint8)
        self.target=cv.GaussianBlur(noise,(3,3),.6)

    def check_transform(self,transform,exposure=1.):
        h,w=self.target.shape[:2]
        source=cv.warpPerspective(self.target,transform,(w,h))
        source=np.clip(source.astype(np.float32)*exposure,0,255).astype(np.uint8)
        H,warped,mask,info=registration.align(source,self.target)
        points=np.float32([[[80,60],[340,60],[80,220],[340,220],[210,140]]])
        mapped=cv.perspectiveTransform(cv.perspectiveTransform(points,transform),H)
        self.assertLess(float(np.max(np.linalg.norm(mapped-points,axis=2))),2.)
        self.assertGreater(mask.mean(),.8)
        return info

    def test_rotation_scale_exposure(self):
        M=cv.getRotationMatrix2D((210,140),4.,1.025)
        M[:,2]+=[7,-5]
        self.check_transform(np.vstack([M,[0,0,1]]),.65)

    def test_affine_handheld_variation(self):
        H=np.array([[1.,.045,-7.],[-.02,.985,8.],[0,0,1.]])
        self.check_transform(H)

    def test_phase_fallback_when_features_fail(self):
        H=np.array([[1.,0,7.],[0,1,-5.],[0,0,1.]])
        with patch("registration.feature_estimate",side_effect=ValueError("No features")):
            info=self.check_transform(H)
        self.assertEqual(info["method"],"phase-correlation")
        self.assertEqual(len(info["fallback_attempts"]),2)

    def test_reject_unrelated_or_blank(self):
        blank=np.full_like(self.target,100)
        with self.assertRaises(ValueError):registration.align(blank,self.target)
        other=np.random.default_rng(111).integers(0,255,self.target.shape,np.uint8)
        with self.assertRaises(ValueError):registration.align(other,self.target)

    def test_reference_retry_after_weak_anchor(self):
        frames=[self.target.copy() for _ in range(3)]
        def estimate(source,target):
            if target is frames[0] or source is frames[0]:
                raise ValueError("Weak anchor")
            return np.eye(3),{"model":"similarity"}
        with patch("registration.choose_reference",return_value=0),patch("registration.estimate",side_effect=estimate):
            ref,accepted,rejected=registration.plan(frames)
        self.assertNotEqual(ref,0)
        self.assertEqual(len(accepted),2)
        self.assertEqual(rejected[0]["index"],0)
        self.assertGreaterEqual(len(accepted[ref][1]["reference_attempts"]),2)


if __name__=="__main__":unittest.main()
