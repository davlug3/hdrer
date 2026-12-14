#!/usr/bin/env python3
"""Experimental offline HDR and panorama CLI."""
import argparse
import json
import math
from pathlib import Path
import sys

import cv2 as cv
import numpy as np


def read_image(path):
    im = cv.imread(str(path), cv.IMREAD_COLOR | cv.IMREAD_ANYDEPTH)
    if im is None:
        raise ValueError(f"Cannot decode {path}")
    if im.dtype != np.uint8 or im.ndim != 3 or im.shape[2] != 3:
        raise ValueError(f"Expected 8-bit color input: {path}")
    return im


def bracket(paths, times):
    t = np.asarray(times, dtype=np.float32)
    if len(paths) < 2 or t.shape != (len(paths),):
        raise ValueError("Supply one shutter time per image, at least two")
    if not np.isfinite(t).all() or (t <= 0).any() or len(set(t.tolist())) != len(t):
        raise ValueError("Shutter times must be positive, finite and distinct")
    order = np.argsort(t)
    return [paths[i] for i in order], t[order]


def load_stack(paths, align=False):
    ims = [read_image(p) for p in paths]
    if any(im.shape != ims[0].shape for im in ims):
        raise ValueError("Bracket images must have matching dimensions")
    if align:
        aligner = cv.createAlignMTB(4, 4, True)
        ref = cv.cvtColor(ims[len(ims)//2], cv.COLOR_BGR2GRAY)
        shifts = [aligner.calculateShift(ref, cv.cvtColor(im, cv.COLOR_BGR2GRAY))
                  for im in ims]
        h, w = ref.shape
        x0 = max(0, max(x for x, y in shifts))
        y0 = max(0, max(y for x, y in shifts))
        x1 = min(w, min(w + x for x, y in shifts))
        y1 = min(h, min(h + y for x, y in shifts))
        if x1 <= x0 or y1 <= y0:
            raise ValueError("Bracket alignment has no common valid region")
        ims = [im[y0-y:y1-y, x0-x:x1-x].copy()
               for im, (x, y) in zip(ims, shifts)]
    return ims


def response(ims, times):
    crf = cv.createCalibrateDebevec(70, 10.0, False).process(ims, times.copy())
    if not np.isfinite(crf).all() or (crf <= 0).any():
        raise ValueError("Invalid camera response; use well-exposed static brackets")
    return crf


def merge(ims, times, crf):
    hdr = cv.createMergeDebevec().process(ims, times.copy(), crf.copy())
    if not np.isfinite(hdr).all() or (hdr < 0).any():
        raise ValueError("Invalid HDR radiance")
    return hdr


def output(path, im, hdr=False):
    p = Path(path)
    if p.exists():
        raise ValueError(f"Output already exists: {p}")
    if hdr and p.suffix.lower() not in (".hdr", ".exr"):
        raise ValueError("True HDR requires .hdr or .exr")
    if not hdr and p.suffix.lower() not in (".jpg", ".jpeg", ".png", ".tif", ".tiff"):
        raise ValueError("SDR output requires JPEG, PNG or TIFF")
    if hdr and p.suffix.lower()=='.hdr':
        import rgbe
        rgbe.write(p,im)
        return
    if not cv.imwrite(str(p), im):
        raise ValueError(f"Could not encode {p}")


def proxy(im):
    h, w = im.shape[:2]
    scale = min(1.0, 1600 / max(h, w))
    small = cv.resize(im, (max(1, round(w * scale)), max(1, round(h * scale))),
                      interpolation=cv.INTER_AREA) if scale < 1 else im
    s = np.diag([small.shape[1] / w, small.shape[0] / h, 1.0])
    from registration import rootsift
    gray=cv.createCLAHE(2.,(8,8)).apply(cv.cvtColor(small,cv.COLOR_BGR2GRAY))
    k, d = cv.SIFT_create(nfeatures=5000,contrastThreshold=.025).detectAndCompute(gray,None)
    d=rootsift(d)
    if d is None or len(k) < 16:
        raise ValueError("Insufficient textured features in reference image")
    return k, d, s, (w, h)


def relative(a, b):
    # Map the current view b into the preceding view a.
    ka, da, sa, _ = a
    kb, db, sb, _ = b
    from registration import mutual
    good=mutual(db,da,cv.NORM_L2,.78)
    if len(good)<16:
        raise ValueError("Insufficient overlap between adjacent views")
    src=np.float32([kb[i].pt for i,j in good])
    dst=np.float32([ka[j].pt for i,j in good])
    H, mask = cv.findHomography(src, dst, cv.RANSAC, 3.0)
    if H is None or mask is None or mask.sum() < 12 or mask.mean() < 0.45:
        raise ValueError("Unreliable panorama homography")
    H = np.linalg.inv(sa) @ H @ sb
    if not np.isfinite(H).all() or abs(np.linalg.det(H)) < 1e-12:
        raise ValueError("Degenerate panorama homography")
    return H


def bounds(H, size):
    w, h = size
    pts = np.float64([[0, 0, 1], [w, 0, 1], [w, h, 1], [0, h, 1]])
    projected = pts @ H.T
    z = projected[:, 2]
    if not np.isfinite(projected).all() or np.min(abs(z)) < 1e-8 or not (
            np.all(z > 0) or np.all(z < 0)):
        raise ValueError("Perspective horizon crosses input; planar mode unsuitable")
    xy = projected[:, :2] / z[:, None]
    return np.floor(xy.min(0)).astype(np.int64), np.ceil(xy.max(0)).astype(np.int64)


def hdr_panorama(manifest, max_mp):
    path = Path(manifest)
    data = json.loads(path.read_text())
    views = []
    features = []
    for view in data["views"]:
        paths, times = bracket([path.parent / p for p in view["images"]], view["times"])
        if views and not np.array_equal(times, views[0][1]):
            raise ValueError("Initial HDR panorama requires identical bracket schedules")
        views.append((paths, times))
        features.append(proxy(read_image(paths[len(paths)//2])))
    if len(views) < 2:
        raise ValueError("Panorama requires at least two views")
    transforms = [np.eye(3)]
    for i in range(1, len(views)):
        H = transforms[-1] @ relative(features[i-1], features[i])
        if abs(H[2, 2]) < 1e-12:
            raise ValueError("Unstable chained transform")
        transforms.append(H / H[2, 2])
    boxes = [bounds(H, f[3]) for H, f in zip(transforms, features)]
    lo = np.min([b[0] for b in boxes], axis=0)
    hi = np.max([b[1] for b in boxes], axis=0)
    w, h = map(int, hi - lo)
    if w <= 0 or h <= 0 or max(w, h) >= 32767 or w*h > max_mp * 1_000_000:
        raise ValueError(f"Canvas {w}x{h} exceeds safe configured limits; no rescaling performed")
    accum = np.zeros((h, w, 3), np.float32)
    weights = np.zeros((h, w), np.float32)
    crf = None
    for i, ((paths, times), H, (a, b)) in enumerate(zip(views, transforms, boxes)):
        print(f"Merge and warp view {i+1}/{len(views)}", file=sys.stderr)
        ims = load_stack(paths)
        if crf is None:
            crf = response(ims, times)
        radiance = merge(ims, times, crf)
        del ims
        rw, rh = map(int, b-a)
        if rw <= 0 or rh <= 0:
            raise ValueError("Invalid warped view bounds")
        shift = np.array([[1., 0., -float(a[0])], [0., 1., -float(a[1])], [0., 0., 1.]])
        local = shift @ H
        mask = cv.warpPerspective(np.full(radiance.shape[:2], 255, np.uint8),
                                  local, (rw, rh), flags=cv.INTER_NEAREST)
        warped = cv.warpPerspective(radiance, local, (rw, rh), flags=cv.INTER_LINEAR,
                                    borderMode=cv.BORDER_REPLICATE)
        del radiance
        distance = cv.distanceTransform(np.pad(mask, 1), cv.DIST_L2, 3)[1:-1, 1:-1]
        weight = np.minimum(distance / 64.0, 1.0)
        x, y = map(int, a-lo)
        accum[y:y+rh, x:x+rw] += warped * weight[..., None]
        weights[y:y+rh, x:x+rw] += weight
    np.divide(accum, np.maximum(weights, 1e-12)[..., None], out=accum)
    return accum


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--threads", type=int, default=2)
    subs = p.add_subparsers(dest="cmd", required=True)
    m = subs.add_parser("merge", help="Merge a static exposure bracket to true HDR")
    m.add_argument("--times", type=float, nargs="+", required=True)
    m.add_argument("--align", action="store_true", help="Experimental MTB translation and crop")
    m.add_argument("-o", "--output", required=True)
    m.add_argument("images", nargs="+")
    s = subs.add_parser("stitch", help="Standard SDR panorama")
    s.add_argument("-o", "--output", required=True)
    s.add_argument("images", nargs="+")
    h = subs.add_parser("hdr-panorama", help="Experimental planar float HDR panorama")
    h.add_argument("manifest")
    h.add_argument("-o", "--output", required=True)
    h.add_argument("--max-mp", type=float, default=12, help="Canvas megapixel limit, not a total RAM guarantee")
    a = subs.add_parser("auto", help="Automatic experimental handheld HDR panorama")
    a.add_argument("folder")
    a.add_argument("-o", "--output", required=True)
    a.add_argument("--max-mp", type=float, default=48)
    a.add_argument("--tile", type=int, default=512)
    a.add_argument("--allow-estimated", action="store_true")
    a.add_argument("--report")
    a.add_argument("--preview")
    a.add_argument("--allow-partial", action="store_true")
    a.add_argument("--projection", choices=["planar", "cylindrical", "spherical"], default="planar")
    a.add_argument("--level", action="store_true", help="Horizontal wave correction for rotational projections")
    a.add_argument("--seam", choices=["feather", "graphcut"], default="feather")
    a.add_argument("--local-refine", action="store_true")
    a.add_argument("--blend", choices=["feather", "multiband"], default="feather")
    a.add_argument("--bands", type=int, choices=range(1,6), default=4)
    a.add_argument("--lens-profile")
    a.add_argument("--checkpoint-dir")
    args = p.parse_args()
    if args.threads < 1:
        p.error("--threads must be positive")
    cv.setNumThreads(args.threads)
    try:
        if Path(args.output).exists():
            raise ValueError("Output already exists")
        if args.cmd == "merge":
            paths, times = bracket(args.images, args.times)
            ims = load_stack(paths, args.align)
            output(args.output, merge(ims, times, response(ims, times)), True)
        elif args.cmd == "stitch":
            if len(args.images) < 2:
                raise ValueError("Stitch requires at least two images")
            status, pano = cv.Stitcher_create(cv.Stitcher_PANORAMA).stitch(
                [read_image(x) for x in args.images])
            if status != cv.Stitcher_OK:
                raise ValueError(f"OpenCV stitch failed with status {status}")
            output(args.output, pano)
        elif args.cmd == "auto":
            import automatic
            if not math.isfinite(args.max_mp) or args.max_mp <= 0 or not 128 <= args.tile <= 2048:
                raise ValueError("Invalid resource limits")
            if args.allow_estimated:
                if args.preview or args.report or args.allow_partial or args.projection != "planar" or args.level or args.seam != "feather" or args.local_refine or args.blend != "feather" or args.lens_profile or args.checkpoint_dir:
                    raise ValueError("Estimated mode writes its own report and supports planar output only; preview and partial flags belong to strict mode")
                automatic.render(args.folder, args.output, args.max_mp, args.tile, True)
            else:
                import auto
                report = args.report or str(args.output) + ".json"
                auto.run(args.folder, args.output, report, args.max_mp, args.preview, args.allow_partial, args.projection, args.level, args.seam, args.local_refine, args.tile, args.blend, args.bands, args.lens_profile, args.checkpoint_dir)
        else:
            if not math.isfinite(args.max_mp) or args.max_mp <= 0:
                raise ValueError("--max-mp must be positive and finite")
            output(args.output, hdr_panorama(args.manifest, args.max_mp), True)
        return 0
    except (ValueError, OSError, KeyError, TypeError, cv.error, np.linalg.LinAlgError, MemoryError) as exc:
        print(f"hdrer: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
