import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from metadata import exposure_info, group_exposure, inventory


class MetadataTests(unittest.TestCase):
    def test_nominal_exposure_changes(self):
        a = exposure_info(dict(ExposureTime=.01, FNumber=4, ISO=100))
        b = exposure_info(dict(ExposureTime=.02, FNumber=4, ISO=200))
        self.assertAlmostEqual(b["log2_relative_signal_proxy"] -
                               a["log2_relative_signal_proxy"], 2)
        c = exposure_info(dict(ExposureTime=.01, FNumber=8, ISO=100))
        self.assertAlmostEqual(a["log2_relative_signal_proxy"] -
                               c["log2_relative_signal_proxy"], 2)

    def test_missing_metadata(self):
        for value in (None, 0, -1, "nan", "inf", True):
            info = exposure_info(dict(ExposureTime=value, FNumber=4, ISO=100))
            self.assertIsNone(info["log2_relative_signal_proxy"])

    def test_missing_metadata_group(self):
        records = [{"exposure":exposure_info({})},
                   {"exposure":exposure_info(dict(ExposureTime=.01, FNumber=4, ISO=100))}]
        result = group_exposure(records)
        self.assertEqual(result["status"], "incomplete-metadata")
        self.assertFalse(result["calibrated"])

    def test_duplicate_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            a, b = Path(tmp)/"a.jpg", Path(tmp)/"b.jpg"
            a.write_bytes(b"same content")
            b.write_bytes(b"same content")
            with patch("metadata.read_tags", return_value=({}, [])):
                records, warnings = inventory([a,b])
            self.assertIsNone(records[0]["duplicate_of"])
            self.assertEqual(records[1]["duplicate_of"], str(a.resolve()))


if __name__ == "__main__":
    unittest.main()
