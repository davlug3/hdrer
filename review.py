"""Apply explicit user-reviewed groups without bypassing image identity checks."""
import json
from pathlib import Path

from metadata import group_exposure


def apply(report, review):
    if review.get("hashes") != [r["sha256"] for r in report["metadata"]]:
        raise ValueError("Photos changed since analysis; analyze again")
    groups=review.get("groups")
    if not isinstance(groups,list) or not groups or any(not isinstance(g,list) or not g for g in groups):
        raise ValueError("Review must contain nonempty groups")
    flat=[i for g in groups for i in g]
    if any(type(i) is not int for i in flat) or sorted(flat)!=list(range(len(report["images"]))):
        raise ValueError("Every analyzed photo must appear exactly once")
    report["automatic_groups"]=report["groups"]
    report["automatic_ambiguities"]=report["ambiguous"]
    report["groups"]=[sorted(g) for g in groups]
    report["ambiguous"]=[]
    report["group_exposure"]=[group_exposure([report["metadata"][i] for i in g]) for g in groups]
    report["reviewed_groups"]=True
    return report


def load(report,path):
    return apply(report,json.loads(Path(path).read_text()))
