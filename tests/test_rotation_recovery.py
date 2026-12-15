import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import numpy as np
import rotation_recovery as rr
import projection


class RotationRecoveryTests(unittest.TestCase):
    def test_metadata_prior_and_inconsistent_lenses(self):
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp)/"analysis.json"
            tags={"Make":"Test","Model":"Camera","FocalLength":4.2,"FocalLengthIn35mmFormat":26}
            with patch.dict(os.environ,{"HDRER_ANALYSIS_FILE":str(path)}):
                path.write_text(json.dumps({"metadata":[{"tags":tags}]*3}))
                self.assertAlmostEqual(rr.metadata_ratio(),26/np.hypot(36,24))
                path.write_text(json.dumps({"metadata":[{"tags":tags},{"tags":{**tags,"FocalLength":6}}]}))
                self.assertIsNone(rr.metadata_ratio())

    def test_known_camera_rotation_with_outliers(self):
        rng=np.random.default_rng(5)
        a=rng.normal(size=(100,3));a[:,2]+=4
        a/=np.linalg.norm(a,axis=1,keepdims=True)
        theta=.25
        R=np.array([[np.cos(theta),0,np.sin(theta)],[0,1,0],[-np.sin(theta),0,np.cos(theta)]])
        b=a@R
        b[:20]=np.roll(b[:20],1,axis=0)
        recovered,keep,error=rr.robust(a,b)
        np.testing.assert_allclose(recovered,R,atol=1e-5)
        self.assertGreaterEqual(keep.sum(),80)
        self.assertLess(error,.001)

    def test_connected_fixed_focal_graph(self):
        rng=np.random.default_rng(18)
        w,h=640,480;ratio=.65;f=ratio*np.hypot(w,h)
        images=[np.zeros((h,w),np.uint8) for _ in range(3)]
        rays=np.column_stack((rng.uniform(-.25,.25,200),rng.uniform(-.25,.25,200),np.ones(200)))
        rotations=[]
        for theta in (0.,.12,-.12):
            rotations.append(np.array([[np.cos(theta),0,np.sin(theta)],[0,1,0],[-np.sin(theta),0,np.cos(theta)]]))
        points=[]
        for R in rotations:
            cam=rays@R
            points.append(cam[:,:2]/cam[:,2,None]*f+[w/2,h/2])
        matches=[(i,j,points[i],points[j]) for i,j in ((0,1),(1,2),(0,2))]
        result,edges,error,_=rr.candidate(images,matches,ratio)
        self.assertEqual(edges,3)
        self.assertLess(error,.001)
        np.testing.assert_allclose(result,rotations,atol=1e-5)

    def test_recovery_on_bad_initial_focal(self):
        solution=(None,None,None,None,{"solver":"shared"})
        with patch("projection._solve",side_effect=ValueError("Implausible focal")),patch("rotation_recovery.solve",return_value=solution):
            result=projection.solve([None,None],[(640,480)]*2,"spherical")
        self.assertEqual(result[-1]["initial_solver_rejection"],"Implausible focal")

    def test_disconnected_graph_rejected(self):
        with self.assertRaisesRegex(ValueError,"Disconnected"):
            rr.candidate([np.zeros((100,100),np.uint8)]*2,[],.6)


if __name__=="__main__":unittest.main()
