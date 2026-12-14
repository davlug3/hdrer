import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch
import webui

ROOT = Path(__file__).resolve().parents[1]


class BootstrapTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.prefix = Path(self.tmp.name)
        (self.prefix / "bin").mkdir()
        (self.prefix / "lib").mkdir()
        self.log = self.prefix / "commands"
        self.env = {**os.environ, "PREFIX": str(self.prefix),
                    "PATH": str(self.prefix / "bin") + ":" + os.environ["PATH"],
                    "COMMAND_LOG": str(self.log)}
        self.stub("pkg", "exit 0")
        self.stub("id", "echo 1000")
        self.stub("python", 'case "$LD_LIBRARY_PATH" in "$PREFIX/lib"|"$PREFIX/lib:"*) ;; *) exit 9 ;; esac; cat >/dev/null; echo "Mock Python probe"; exit 0')
        self.stub("apt-cache", "exit 0")
        self.stub("dpkg", "exit 0")
        self.stub("apt-get", '''
printf '%s\\n' "$*" >> "$COMMAND_LOG"
case "$*" in
  *--reinstall*) touch "$PREFIX/lib/libdbus-1.so" ;;
esac
''')

    def stub(self, name, body):
        p = self.prefix / "bin" / name
        p.write_text("#!/bin/sh\n" + body + "\n")
        p.chmod(0o755)

    def run_setup(self, *args):
        return subprocess.run(["sh", str(ROOT / "setup.sh"), *args],
                              env=self.env, capture_output=True, text=True)

    def test_auto_repairs_missing_dbus(self):
        result = self.run_setup()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        commands = self.log.read_text()
        self.assertIn("install x11-repo", commands)
        self.assertIn("opencv-python exiftool dbus", commands)
        self.assertIn("--reinstall dbus qt6-qtbase", commands)
        self.assertNotIn("upgrade", commands)

    def test_check_only_does_not_install(self):
        result = self.run_setup("--check")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("libdbus-1.so", result.stderr)
        self.assertFalse(self.log.exists())
        (self.prefix / "lib/libdbus-1.so").touch()
        self.assertEqual(self.run_setup("--check").returncode, 0)
        self.assertFalse(self.log.exists())

    def test_upgrade_opt_in(self):
        result = self.run_setup("--upgrade", "--repair")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("upgrade", self.log.read_text())

    def test_invalid_option(self):
        self.assertEqual(self.run_setup("--invalid").returncode, 2)
        self.assertFalse(self.log.exists())

    def test_worker_linker_path(self):
        with patch.dict(os.environ, {"PREFIX": str(self.prefix),
                         "LD_LIBRARY_PATH": "/existing:" + str(self.prefix / "lib")}, clear=True):
            env = webui.worker_environment()
            self.assertEqual(env["LD_LIBRARY_PATH"], str(self.prefix / "lib") + ":/existing")
            self.assertEqual(os.environ["LD_LIBRARY_PATH"], "/existing:" + str(self.prefix / "lib"))
        with patch.dict(os.environ, {"LD_LIBRARY_PATH": "/desktop/lib"}, clear=True):
            self.assertEqual(webui.worker_environment()["LD_LIBRARY_PATH"], "/desktop/lib")

    def test_launcher_linker_path(self):
        (self.prefix / "lib/libdbus-1.so").touch()
        result = subprocess.run(["sh", str(ROOT / "start.sh")], env=self.env,
                                capture_output=True, text=True, input="")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(self.log.exists())

    def test_shell_syntax(self):
        for name in ("setup.sh", "start.sh"):
            subprocess.run(["sh", "-n", str(ROOT / name)], check=True)


if __name__ == "__main__":
    unittest.main()
