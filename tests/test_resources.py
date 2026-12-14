import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import resources


class ResourceTests(unittest.TestCase):
    def test_cpu_delta_and_rss(self):
        with tempfile.TemporaryDirectory() as tmp:
            monitor=resources.Monitor()
            with patch("resources._proc",side_effect=[(100,4096,1),(200,8192,2),(200,8192,1),(300,16384,2)]), \
                 patch("resources.time.monotonic",side_effect=[10.,11.]), \
                 patch("resources._cores",return_value=4), \
                 patch("resources.os.sysconf",return_value=100):
                first=monitor.sample(tmp,123456)
                second=monitor.sample(tmp,123456)
            self.assertIsNone(first["cpu_percent"])
            self.assertEqual(first["rss_bytes"],12288)
            self.assertEqual(second["cpu_percent"],50.)
            self.assertEqual(second["peak_rss_bytes"],24576)

    def test_restricted_proc_does_not_break_polling(self):
        with tempfile.TemporaryDirectory() as tmp,patch("resources._proc",return_value=None),patch("resources._mem",return_value=(None,None)):
            reading=resources.Monitor().sample(tmp,123456)
            self.assertIsNone(reading["cpu_percent"])
            self.assertIsNone(reading["rss_bytes"])
            self.assertIsNone(reading["ram_total_bytes"])
            self.assertGreater(reading["disk_total_bytes"],0)

    def test_storage_and_scratch(self):
        with tempfile.TemporaryDirectory() as tmp:
            root=Path(tmp);(root/"hdrer-scratch").mkdir()
            original=root/"original.jpg";original.write_bytes(b"a"*8192)
            scratch=root/"hdrer-scratch"/"frame.npy";scratch.write_bytes(b"x"*16384)
            allocated,temporary=resources._allocated(root)
            self.assertEqual(temporary,scratch.stat().st_blocks*512)
            self.assertEqual(allocated,temporary+original.stat().st_blocks*512)

    def test_current_process_reading(self):
        with tempfile.TemporaryDirectory() as tmp:
            reading=resources.Monitor().sample(tmp)
            self.assertFalse(reading["worker_active"])
            self.assertGreater(reading["cpu_cores"],0)
            self.assertGreater(reading["disk_total_bytes"],0)


if __name__=="__main__":unittest.main()
