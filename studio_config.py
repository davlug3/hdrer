"""Shared processing configuration helpers (independent of any application UI)."""
import os
from pathlib import Path

import focal_calibration
import performance
import workflows

BASE = Path(__file__).resolve().parent
EXT = {".jpg", ".jpeg", ".png", ".dng", ".cr2", ".cr3", ".nef", ".arw", ".raf", ".orf", ".rw2", ".pef"}
ENCODED = {".jpg", ".jpeg", ".png"}
RAW = EXT - ENCODED
MAX_FILE = 256 * 1024**2
MAX_FILES = 250


def photo_mode(paths):
    kinds = {"jpeg" if p.suffix.lower() in ENCODED else "raw" if p.suffix.lower() in RAW else "unsupported" for p in paths}
    if not kinds:
        return None
    return next(iter(kinds)) if kinds in ({"jpeg"}, {"raw"}) else "mixed"


def worker_environment():
    """Add the native Termux library path for child processing processes."""
    env = os.environ.copy()
    prefix = env.get("PREFIX")
    if prefix and (Path(prefix) / "bin/pkg").is_file() and (Path(prefix) / "lib").is_dir():
        lib = str(Path(prefix) / "lib")
        paths = [p for p in env.get("LD_LIBRARY_PATH", "").split(":") if p and p != lib]
        env["LD_LIBRARY_PATH"] = ":".join([lib, *paths])
    return env


def validate_settings(data):
    mode = data.get("mode", "jpeg")
    projection = data.get("projection", "auto")
    workflow = data.get("workflow", "auto")
    purpose = data.get("stack_purpose", "noise_reduce" if workflow == "denoise" else "auto")
    if workflow == "denoise":
        workflow = "stack_merge"
    if purpose not in ("auto", "noise_reduce", "remove_people", "clean_plate"):
        raise ValueError("Invalid stack purpose")
    quality = data.get("quality", "best")
    profile = data.get("performance", "adaptive")
    if profile not in performance.MODES:
        raise ValueError("Invalid performance profile")
    mp = data.get("mp", 0)
    diagnostic_angle = data.get("diagnostic_angle", 0)
    if type(diagnostic_angle) is not int or not 0 <= diagnostic_angle <= MAX_FILES:
        raise ValueError("Diagnostic angle must be 0 (off) or a reviewed angle number")
    if mode not in ("jpeg", "raw") or projection not in ("auto", "planar", "cylindrical", "spherical") or workflow not in workflows.WORKFLOWS or quality not in ("best", "fast"):
        raise ValueError("Invalid processing settings")
    if type(mp) is not int or not 0 <= mp <= 200:
        raise ValueError("Output limit must be 0 (automatic) or 1–200 MP")
    return {
        "mode": mode, "workflow": workflow, "stack_purpose": purpose,
        "projection": projection, "quality": quality, "mp": mp,
        "crop": data.get("crop", True) is not False,
        "diagnostic_angle": diagnostic_angle,
        "partial": data.get("partial") is True,
        "fit_output": data.get("fit_output") is True,
        "performance": profile,
        "focal": focal_calibration.validate(data.get("focal")),
    }
