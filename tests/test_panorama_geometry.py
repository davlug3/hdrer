import unittest
from unittest.mock import patch
import numpy as np
import panorama_geometry as geom


class PanoramaGeometryTests(unittest.TestCase):
    def test_translation_is_valid(self):
        H=np.array([[1.,0,700],[0,1,50],[0,0,1]])
        self.assertAlmostEqual(geom.view_quality(H,(1000,800)),0.)

    def test_reject_collapsed_and_reflected_view(self):
        for H in (np.diag([1.,.04,1.]),np.diag([-1.,1.,1.]),
                  np.array([[1.,0,0],[0,1,0],[-.0009,0,1.]])):
            with self.subTest(H=H):
                with self.assertRaises(ValueError):geom.view_quality(H,(1000,800))

    def test_rebase_prefers_central_reference(self):
        transforms=[np.diag([.5,.5,1.]),np.eye(3),np.diag([2.,2.,1.])]
        result,anchor=geom.rebase(transforms,[(1000,800)]*3)
        self.assertEqual(anchor,1)
        np.testing.assert_allclose(result[anchor],np.eye(3))

    def test_reject_bad_global_geometry(self):
        with self.assertRaisesRegex(ValueError,"every reference"):
            geom.rebase([np.eye(3),np.diag([1.,.01,1.])],[(1000,800)]*2)

    def test_consistent_translation_graph(self):
        H=np.array([[1.,0,600],[0,1,0],[0,0,1.]])
        feats=[(None,None,None,(1000,800))]*3
        with patch("panorama_geometry.match",side_effect=[(H,.7),ValueError("no overlap"),(H,.8)]):
            transforms,loops,_=geom.solve(feats)
        self.assertEqual(len(loops),2)
        relative=np.linalg.inv(transforms[0])@transforms[2]
        np.testing.assert_allclose(relative,H@H,atol=1e-8)


if __name__=="__main__":unittest.main()
