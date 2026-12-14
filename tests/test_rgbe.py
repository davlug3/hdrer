import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import numpy as np
import cv2 as cv
import rgbe
import hdrer
import studio_worker


class RGBETests(unittest.TestCase):
    def test_roundtrip_and_interoperability(self):
        rng=np.random.default_rng(72)
        with tempfile.TemporaryDirectory() as tmp:
            for w in (5,8,131,300):
                im=rng.uniform(.1,1.,(12,w,3)).astype(np.float32)*np.geomspace(.01,2000,w).astype(np.float32)[None,:,None]
                im[0]=0
                path=Path(tmp)/f"{w}.hdr"
                rgbe.write(path,im)
                decoded=rgbe.read(path)
                error=np.max(np.abs(decoded-im),axis=2)
                self.assertTrue(np.all(error<=im.max(axis=2)/128+1e-6))
                if cv.haveImageReader(str(path)):
                    np.testing.assert_allclose(cv.imread(str(path),cv.IMREAD_UNCHANGED),decoded,rtol=.00001,atol=1e-6)
                with self.assertRaises(ValueError):rgbe.write(path,im)

    def test_native_master_without_cv_codec(self):
        im=np.full((16,24,3),12.,np.float32)
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp);master=p/"master.hdr"
            with patch("hdrer.cv.imwrite",side_effect=AssertionError("No OpenCV HDR encoder")):
                hdrer.output(master,im,True)
            with patch("studio_worker.cv.imread",side_effect=AssertionError("No OpenCV HDR decoder")):
                studio_worker.export(master,p/"preview.png")
            self.assertTrue((p/"preview.png").exists())
            studio_worker.export(master,p/"copy.hdr")
            self.assertEqual(master.read_bytes(),(p/"copy.hdr").read_bytes())
            np.testing.assert_array_equal(rgbe.read(master),im)

    def test_read_opencv_rle(self):
        im=np.full((20,140,3),[1.,2.,4.],np.float32)
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp)/"opencv.hdr"
            if not cv.haveImageWriter(str(p)):self.skipTest("Optional OpenCV HDR encoder unavailable")
            self.assertTrue(cv.imwrite(str(p),im))
            np.testing.assert_array_equal(rgbe.read(p),im)

    def test_android_without_hard_links(self):
        im=np.full((12,24,3),12.,np.float32)
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp)/"android.hdr"
            with patch.object(rgbe.os,"link",None,create=True):
                rgbe.write(p,im)
                np.testing.assert_array_equal(rgbe.read(p),im)
                original=p.read_bytes()
                with self.assertRaises(ValueError):rgbe.write(p,im*2)
                self.assertEqual(p.read_bytes(),original)
                other=Path(tmp)/"failed.hdr"
                with patch("rgbe.shutil.copyfileobj",side_effect=OSError("disk full")):
                    with self.assertRaises(OSError):rgbe.write(other,im)
                self.assertFalse(other.exists())
                self.assertFalse(list(Path(tmp).glob(".rgbe-*")))

    def test_invalid_and_truncated_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            p=Path(tmp)/"bad.hdr"
            with self.assertRaises(ValueError):rgbe.write(p,np.full((5,10,3),-1.,np.float32))
            self.assertFalse(p.exists())
            rgbe.write(p,np.ones((5,10,3),np.float32))
            p.write_bytes(p.read_bytes()[:-3])
            with self.assertRaises(ValueError):rgbe.read(p)


if __name__=="__main__":unittest.main()
