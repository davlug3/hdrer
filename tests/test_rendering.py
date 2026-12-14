import tempfile
import unittest
from pathlib import Path

import cv2 as cv
import numpy as np

import auto
import projection
import tiles


class RenderingTests(unittest.TestCase):
    def test_tile_equivalence(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp)
            files=[]
            for i in range(2):
                image=np.full((170,200,3),4.+2*i,np.float32)
                mask=np.ones(image.shape[:2],bool)
                mask[45:70,55:80]=False
                f=root/f"view{i}.npz"
                np.savez(f,hdr=image,mask=mask)
                files.append(f)
            features=[(None,None,None,(200,170))]*2
            transforms=[np.eye(3),np.array([[1.,0,70],[0,1,10],[0,0,1]])]
            reference,refmask=auto.compose(files,features,transforms,1)
            result,mask=tiles.compose(files,features,transforms,1,root,tile=128)
            np.testing.assert_array_equal(mask,refmask)
            np.testing.assert_allclose(result,reference,atol=.03)
            self.assertGreater(result.max(),1.)

    def test_global_rotational_solution(self):
        cv.setNumThreads(2)
        rng=np.random.default_rng(3)
        base=rng.integers(0,256,(320,500),np.uint8)
        K=np.array([[420.,0.,250.],[0.,420.,160.],[0.,0.,1.]])
        angle=.20
        R=np.array([[np.cos(angle),0,np.sin(angle)],[0,1,0],
                    [-np.sin(angle),0,np.cos(angle)]])
        other=cv.warpPerspective(base,K@R@np.linalg.inv(K),(500,320))
        solution=projection.solve([base,other],[(500,320)]*2,"cylindrical")
        self.assertTrue(solution[-1]["bundle_adjusted"])
        with tempfile.TemporaryDirectory() as tmp:
            files=[]
            for i in range(2):
                f=Path(tmp)/f"{i}.npz"
                np.savez(f,hdr=np.full((320,500,3),5.,np.float32),
                         mask=np.ones((320,500),bool))
                files.append(f)
            hdr,mask=projection.compose(files,solution,2,tmp)
            self.assertGreater(float(mask.mean()),.5)
            np.testing.assert_allclose(hdr[mask],5.,atol=.01)


if __name__=="__main__":
    unittest.main()
