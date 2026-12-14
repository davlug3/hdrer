"""Read-only image inventory. Exposure proxy is not calibrated radiance."""
import hashlib
import json
import math
from pathlib import Path
import shutil
import subprocess

TAGS = ("ExposureTime", "FNumber", "ISO", "ExposureCompensation",
        "DateTimeOriginal", "SubSecTimeOriginal", "OffsetTimeOriginal",
        "Make", "Model", "LensModel", "FocalLength", "FocalLengthIn35mmFormat",
        "Orientation", "ImageWidth", "ImageHeight", "WhiteBalance", "ColorSpace")


def positive(value):
    if isinstance(value, bool):
        return None
    try:
        x = float(value)
        return x if math.isfinite(x) and x > 0 else None
    except (ValueError, TypeError, OverflowError):
        return None


def exposure_info(tags):
    shutter, aperture, iso = (positive(tags.get(k))
                              for k in ("ExposureTime", "FNumber", "ISO"))
    # Approximate encoded brightness exposure, not sensor photon exposure.
    # ISO gain and camera processing may differ; do not feed this to HDR merge
    # without response/photometric compatibility validation.
    log_signal = None
    if all(v is not None for v in (shutter, aperture, iso)):
        log_signal = math.log2(shutter) - 2 * math.log2(aperture) + math.log2(iso / 100)
    return {"shutter_seconds": shutter, "f_number": aperture, "iso": iso,
            "log2_relative_signal_proxy": log_signal,
            "status": "nominal-uncalibrated" if log_signal is not None else "missing-metadata"}


def sha256(path):
    h = hashlib.sha256()
    with Path(path).open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def read_tags(paths):
    exe = shutil.which("exiftool")
    if not exe:
        return {}, ["ExifTool unavailable; exposure metadata not read. Install pkg install exiftool."]
    result, warnings = {}, []
    for offset in range(0, len(paths), 32):
        batch = paths[offset:offset + 32]
        try:
            proc = subprocess.run([exe, "-j", "-n", *("-" + tag for tag in TAGS),
                                   *map(str, batch)], capture_output=True, text=True,
                                  timeout=120, check=False)
            if proc.returncode:
                warnings.append(f"ExifTool batch {offset // 32 + 1} reported errors")
            for item in json.loads(proc.stdout):
                source = item.get("SourceFile")
                if source:
                    result[str(Path(source).resolve())] = {
                        k: item[k] for k in TAGS if k in item}
        except (OSError, subprocess.TimeoutExpired, ValueError, TypeError) as exc:
            warnings.append(f"ExifTool batch failed: {exc}")
    return result, warnings


def inventory(paths):
    paths = [Path(p).resolve() for p in paths]
    tags, warnings = read_tags(paths)
    records, seen = [], {}
    for path in paths:
        key = str(path)
        raw = tags.get(key, {})
        record = {"path": key, "tags": raw, "exposure": exposure_info(raw)}
        try:
            digest = sha256(path)
            record["sha256"] = digest
            record["duplicate_of"] = seen.get(digest)
            if digest not in seen:
                seen[digest] = key
        except OSError as exc:
            record["error"] = str(exc)
        records.append(record)
    return records, warnings


def group_exposure(records):
    known = [r["exposure"]["log2_relative_signal_proxy"] for r in records
             if r["exposure"]["log2_relative_signal_proxy"] is not None]
    missing = len(records) - len(known)
    distinct = sorted(set(round(x, 2) for x in known))
    return {"count": len(records), "missing_metadata": missing,
            "nominal_distinct_levels": len(distinct),
            "nominal_span_stops": max(known) - min(known) if known else None,
            "status": "singleton" if len(records) == 1 else
                      "incomplete-metadata" if missing else
                      "nominal-bracket" if len(distinct) > 1 else "same-nominal-exposure",
            "calibrated": False}
