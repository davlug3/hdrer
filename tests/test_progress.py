import importlib
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import progress


class ProgressTests(unittest.TestCase):
    def test_nested_progress_and_stage_metrics(self):
        with tempfile.TemporaryDirectory() as tmp:
            target=Path(tmp)/"progress.json"
            with patch.dict(os.environ,{"HDRER_PROGRESS_FILE":str(target)}):
                importlib.reload(progress)
                progress.phase("Angle 2 of 3",.2,.6)
                progress.segment("Alignment",.25,.75)
                progress.step("Frame 1",0,.5)
                progress.update("Warp",0,100)
                with patch("progress.time.monotonic",return_value=progress._stage_started+5):
                    progress.update("Warp",50,100,"Rows")
                data=json.loads(target.read_text())
                self.assertEqual(data["done"],50)
                self.assertEqual(data["total"],100)
                self.assertEqual(data["overall"],35)
                self.assertEqual(data["stage_eta_seconds"],5)
                self.assertEqual(data["path"],["Angle 2 of 3","Alignment","Frame 1"])
                progress.update("Next operation")
                self.assertGreaterEqual(json.loads(target.read_text())["overall"],35)
                progress.phase("Finish",.99,1)
                progress.update("Write",100,100)
                self.assertLess(json.loads(target.read_text())["overall"],100)
                self.assertFalse(target.with_suffix(".tmp").exists())
        importlib.reload(progress)

    def test_recovery_restarts_percentage(self):
        with tempfile.TemporaryDirectory() as tmp,patch.dict(os.environ,{"HDRER_PROGRESS_FILE":str(Path(tmp)/"progress.json")}):
            importlib.reload(progress)
            progress.phase("Initial projection",.72,.8)
            progress.update("Solve",9,10)
            progress.restart("Planar recovery")
            progress.phase("Analyze",0,.12)
            progress.update("Extract",1,2)
            self.assertEqual(json.loads((Path(tmp)/"progress.json").read_text())["overall"],6)
        importlib.reload(progress)

    def test_verbose_cli_without_destination(self):
        with patch.dict(os.environ,{"HDRER_VERBOSE":"1"},clear=True):
            importlib.reload(progress)
            with patch("builtins.print") as output:
                progress.phase("Decode",0,.5)
                progress.update("Read rows",10,20,"Rows")
                self.assertIn("[10/20]",output.call_args.args[0])
        importlib.reload(progress)

    def test_disabled_without_destination(self):
        with patch.dict(os.environ,{},clear=True):
            progress.update("No telemetry requested",1,1)


if __name__=="__main__":unittest.main()
