"""Studio JPEG HDR automatic projection recovery.

Only used when the user selects Automatic. Retry camera geometry rejection,
not memory, disk, registration, encoding or unrelated failures. The underlying
angle pipeline and checkpoint fingerprints are unchanged.
"""
import argparse
import json
import os
from pathlib import Path
import sys

import auto
import progress


def run(argv):
    p=argparse.ArgumentParser(add_help=False)
    p.add_argument("--report",required=True)
    p.add_argument("-o","--output",required=True)
    p.add_argument("--preview")
    p.add_argument("--projection",choices=["spherical"],required=True)
    args,_=p.parse_known_args(argv)
    report_path=Path(args.report)
    old_argv=sys.argv
    try:
        sys.argv=[old_argv[0],*argv]
        code=auto.main()
        if code==0 or not report_path.is_file():
            return code
        report=json.loads(report_path.read_text())
        reason=report.get("error","")
        if (os.environ.get("HDRER_FOCAL_RATIO") is not None or report.get("status")!="failed" or not reason.startswith("Rotational geometry: ")
            or Path(args.output).exists() or (args.preview and Path(args.preview).exists())):
            return code
        # Preserve the first diagnostic instead of overwriting it.
        first=report_path.with_name("geometry-spherical.json")
        if first.exists():
            raise ValueError("Previous geometry diagnostic already exists")
        report_path.rename(first)
        print(f"Automatic projection: spherical rejected ({reason}). "
              "Retrying planar geometry; completed angle checkpoints will be reused when valid.",flush=True)
        progress.restart("Spherical geometry rejected; retrying planar using completed angle checkpoints")
        retry=list(argv)
        index=retry.index("--projection")
        retry[index+1]="planar"
        retry=[item for item in retry if item!="--level"]
        sys.argv=[old_argv[0],*retry]
        previous=os.environ.get("HDRER_DIAGNOSTICS_RETRY")
        os.environ["HDRER_DIAGNOSTICS_RETRY"]="1"
        try:
            code=auto.main()
        finally:
            if previous is None:os.environ.pop("HDRER_DIAGNOSTICS_RETRY",None)
            else:os.environ["HDRER_DIAGNOSTICS_RETRY"]=previous
        if report_path.is_file():
            final=json.loads(report_path.read_text())
            final["projection_attempts"]=[{"mode":"spherical","status":"rejected","reason":reason},
                                          {"mode":"planar","status":final.get("status","unknown")}]
            final.setdefault("warnings",[]).append("Automatic projection selected planar after spherical geometry was rejected: "+reason)
            tmp=report_path.with_suffix(".projection.tmp")
            try:
                tmp.write_text(json.dumps(final,indent=2,allow_nan=False))
                os.replace(tmp,report_path)
            finally:
                tmp.unlink(missing_ok=True)
        return code
    finally:
        sys.argv=old_argv


if __name__=="__main__":
    sys.exit(run(sys.argv[1:]))
