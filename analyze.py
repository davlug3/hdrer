#!/usr/bin/env python3
"""Conservative same-angle grouping; report, not a render manifest."""
import argparse
import itertools
import json
from pathlib import Path
import sys

import progress
import performance
import cv2 as cv
import numpy as np

from metadata import inventory, group_exposure
from registration import rootsift, phase_estimate


def features(path):
    im = cv.imread(str(path), cv.IMREAD_COLOR)
    if im is None:
        raise ValueError("Cannot decode image")
    h, w = im.shape[:2]
    s = min(1., 1000 / max(h, w))
    im = cv.resize(im, (max(1, round(w*s)), max(1, round(h*s))),
                   interpolation=cv.INTER_AREA)
    gray = cv.cvtColor(im, cv.COLOR_BGR2GRAY)
    gray = cv.createCLAHE(clipLimit=2., tileGridSize=(8, 8)).apply(gray)
    k, d = cv.SIFT_create(nfeatures=3500,contrastThreshold=.025).detectAndCompute(gray, None)
    factor=min(1.,480/max(gray.shape))
    low=cv.resize(gray,(max(1,round(gray.shape[1]*factor)),max(1,round(gray.shape[0]*factor))),interpolation=cv.INTER_AREA) if factor<1 else gray
    return k, rootsift(d), gray.shape, low


def matches(a, b):
    if a is None or b is None or len(a) < 2 or len(b) < 2:
        return {}
    pairs = cv.BFMatcher(cv.NORM_L2).knnMatch(a, b, k=2)
    return {p[0].queryIdx: p[0].trainIdx for p in pairs
            if len(p) == 2 and p[0].distance < .78*p[1].distance}


def compare(a, b):
    ka, da, (ha, wa) = a[:3]
    kb, db, (hb, wb) = b[:3]
    ab, ba = matches(da, db), matches(db, da)
    m = [(i, j) for i, j in ab.items() if ba.get(j) == i]
    result = {"matches": len(m), "relation": "unverified"}
    if len(m) < 16:
        return result
    src = np.float32([ka[i].pt for i, j in m])
    dst = np.float32([kb[j].pt for i, j in m])
    H, mask = cv.findHomography(src, dst, cv.RANSAC, 3.)
    if H is None or mask is None or not np.isfinite(H).all():
        return result
    keep = mask.ravel().astype(bool)
    if keep.sum() < 14 or keep.mean() < .55:
        return result
    hull_a = cv.contourArea(cv.convexHull(src[keep])) / (wa*ha)
    hull_b = cv.contourArea(cv.convexHull(dst[keep])) / (wb*hb)
    if min(hull_a, hull_b) < .08:
        return result

    def metrics(H, w, h, tw, th):
        corners = np.float32([[0, 0], [w, 0], [w, h], [0, h]])
        target = np.float32([[0, 0], [tw, 0], [tw, th], [0, th]])
        den = corners @ H[2, :2] + H[2, 2]
        if not (np.all(den > 1e-8) or np.all(den < -1e-8)):
            raise ValueError("Perspective horizon")
        poly = cv.perspectiveTransform(corners[None], H)[0]
        if not np.isfinite(poly).all() or not cv.isContourConvex(poly):
            raise ValueError("Invalid projected polygon")
        area = cv.contourArea(poly)
        if area < 1:
            raise ValueError("Degenerate polygon")
        intersection, _ = cv.intersectConvexConvex(poly, target)
        overlap = min(intersection/area, intersection/(tw*th))
        center = cv.perspectiveTransform(np.float32([[[w/2, h/2]]]), H)[0,0]
        displacement = np.linalg.norm((center - [tw/2, th/2]) / [tw, th])
        return float(overlap), float(displacement), float(area/(tw*th))

    try:
        f = metrics(H, wa, ha, wb, hb)
        r = metrics(np.linalg.inv(H), wb, hb, wa, ha)
    except (ValueError, np.linalg.LinAlgError, cv.error):
        return result
    overlap = min(f[0], r[0])
    center = max(f[1], r[1])
    result.update(inliers=int(keep.sum()), inlier_ratio=float(keep.mean()),
                  overlap=overlap, center_shift=center,
                  coverage=float(min(hull_a,hull_b)))
    # Provisional conservative thresholds, not calibrated on handheld datasets.
    if overlap >= .78 and center <= .13 and all(.75 <= x[2] <= 1.33 for x in (f,r)):
        result["relation"] = "same-angle-candidate"
    elif overlap >= .15:
        result["relation"] = "panorama-overlap"
    return result


def compare_with_fallback(a,b,allow_phase=True):
    result=compare(a,b)
    if result["relation"]!="unverified" or not allow_phase:
        return result
    if len(a)<4 or len(b)<4 or a[3].shape!=b[3].shape:
        return result
    try:
        H,info=phase_estimate(a[3],b[3])
        h,w=b[3].shape
        dx,dy=abs(H[0,2]),abs(H[1,2])
        overlap=max(0.,1-dx/w)*max(0.,1-dy/h)
        center=float(np.hypot(dx/w,dy/h))
        if overlap>=.78 and center<=.13:
            result.update(relation="same-angle-candidate",overlap=float(overlap),
                          center_shift=center,method="verified-phase-correlation",
                          spatial_correlation=info["spatial_correlation"])
    except (ValueError,cv.error,np.linalg.LinAlgError):
        pass
    return result


def cluster(n, pairs):
    # Complete-link grouping prevents A~B~C from implying A~C.
    groups = [{i} for i in range(n)]
    candidates = sorted((p for p in pairs if p["relation"] == "same-angle-candidate"),
                        key=lambda p: (-p["overlap"], p["center_shift"], p["a"], p["b"]))
    edges = {tuple(sorted((p["a"], p["b"]))) for p in candidates}
    for p in candidates:
        a = next(g for g in groups if p["a"] in g)
        b = next(g for g in groups if p["b"] in g)
        if a is b:
            continue
        if all(tuple(sorted((i,j))) in edges for i in a for j in b):
            groups.remove(a)
            groups.remove(b)
            groups.append(a | b)
    return sorted([sorted(g) for g in groups])


def analyze(folder):
    paths = sorted(p for p in Path(folder).iterdir()
                   if p.is_file() and p.suffix.lower() in {".jpg",".jpeg",".png"})
    if not paths:
        raise ValueError("No JPEG or PNG inputs found")
    progress.segment('Read metadata',0,.10)
    progress.update('Read metadata and detect duplicates',detail=f'{len(paths)} source files')
    records, warnings = inventory(paths)
    images, feats, errors, duplicates, selected = [], [], [], [], []
    progress.segment('Extract image features',.10,.45)
    for index,record in enumerate(records):
        progress.update('Extract image features',index,len(records),Path(record['path']).name)
        path = record["path"]
        if record.get("error"):
            errors.append({"path": path, "reason": record["error"]})
            continue
        if record.get("duplicate_of"):
            duplicates.append({"path": path, "duplicate_of": record["duplicate_of"]})
            continue
        try:
            feats.append(features(path))
            images.append(path)
            selected.append(record)
        except (ValueError, cv.error) as exc:
            errors.append({"path": path, "reason": str(exc)})
    progress.segment('Compare overlaps',.45,.95)
    pairs = []
    total=len(images)*(len(images)-1)//2
    import frame_store
    workers=performance.workers_for(frame_store.memory_budget(),32*1024**2)
    def compare_pair(pair):
        i,j=pair
        return {"a":i,"b":j,**compare_with_fallback(feats[i],feats[j],allow_phase=len(images)<=24)}
    progress.update("Schedule overlap comparisons",detail=f"{workers} parallel jobs; {total} pairs")
    for result in performance.ordered_map(compare_pair,itertools.combinations(range(len(images)),2),workers):
        pairs.append(result)
        progress.update("Compare photo overlaps",len(pairs),total,
                        f"Photo {result['a']+1} vs {result['b']+1}; {workers} workers")
    progress.segment('Finalize angle groups',.95,1)
    progress.update('Group viewing angles',detail=f'{len(pairs)} comparisons completed')
    groups = cluster(len(images), pairs)
    membership = {i: k for k,g in enumerate(groups) for i in g}
    ambiguous = [p for p in pairs if p["relation"] == "same-angle-candidate"
                 and membership[p["a"]] != membership[p["b"]]]
    return {"status":"candidate-analysis-only",
            "images":images, "groups":groups, "pairs":pairs, "ambiguous":ambiguous,
            "metadata":selected,
            "group_exposure":[group_exposure([selected[i] for i in g]) for g in groups],
            "duplicates":duplicates, "rejected":errors,
            "warnings":warnings + ["Provisional thresholds; inspect groups.",
            "Exposure proxies are uncalibrated; analysis is not a completed render."]}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("folder")
    p.add_argument("-o", "--output", required=True)
    a = p.parse_args()
    performance.configure(cv)
    try:
        report = analyze(a.folder)
        with Path(a.output).open("x") as f:
            json.dump(report, f, indent=2, allow_nan=False)
        print(f"{len(report['images'])} images; {len(report['groups'])} candidate groups")
        return 0
    except (ValueError, OSError, cv.error) as exc:
        print(f"hdrer analyze: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
