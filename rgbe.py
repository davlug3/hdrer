"""Radiance RGBE scanline codec for nonnegative scene-linear BGR images.

RGBE has shared-exponent quantization, not lossless float storage. Standard
-Y +X orientation; reject unsupported formats instead of guessing.
"""
import os
import errno
import shutil
from pathlib import Path
import tempfile
import progress
import numpy as np


def _encode_row(bgr):
    rgb=bgr[:,::-1].astype(np.float64)
    if not np.isfinite(rgb).all() or np.any(rgb<0):
        raise ValueError("RGBE requires finite nonnegative radiance")
    maximum=rgb.max(axis=1)
    frac,exp=np.frexp(maximum)
    active=maximum>=np.ldexp(1.,-128)
    if np.any(exp[active]>127):
        raise ValueError("Radiance exceeds RGBE exponent range")
    # Explicitly reject nonzero values below representable shared exponent.
    if np.any((maximum>0)&~active):
        raise ValueError("Radiance below RGBE exponent range")
    row=np.zeros((len(rgb),4),np.uint8)
    row[active,:3]=np.floor(np.ldexp(rgb[active],(8-exp[active])[:,None])).astype(np.uint8)
    row[active,3]=(exp[active]+128).astype(np.uint8)
    return row


def write(path,image):
    path=Path(path)
    if image.ndim!=3 or image.shape[2]!=3 or not np.issubdtype(image.dtype,np.floating):
        raise ValueError("RGBE requires a floating-point BGR image")
    h,w=image.shape[:2]
    if min(h,w)<1 or h*w>200_000_000:
        raise ValueError("RGBE image dimensions exceed safety limits")
    if path.exists():raise ValueError("Output already exists")
    fd,tmp=tempfile.mkstemp(prefix=".rgbe-",dir=path.parent)
    try:
        with os.fdopen(fd,"wb") as f:
            f.write(f"#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y {h} +X {w}\n".encode("ascii"))
            for y in range(h):
                progress.update('Encode HDR scanlines',y,h,'Radiance RGBE')
                row=_encode_row(image[y])
                if 8<=w<=32767:
                    f.write(bytes((2,2,w>>8,w&255)))
                    # Literal RLE packets are standard Radiance encoding.
                    for c in range(4):
                        channel=row[:,c]
                        for x in range(0,w,128):
                            part=channel[x:x+128]
                            f.write(bytes((len(part),)))
                            f.write(part.tobytes())
                else:
                    f.write(row.tobytes())
            f.flush()
        _publish(tmp,path)
    finally:
        Path(tmp).unlink(missing_ok=True)


def _publish(tmp,path):
    """Publish without replacing an existing file, even without hard links."""
    link=getattr(os,"link",None)
    if link is not None:
        try:
            link(tmp,path)
            return
        except FileExistsError:
            raise ValueError("Output already exists") from None
        except OSError as exc:
            if exc.errno not in (errno.ENOSYS,errno.EOPNOTSUPP,errno.EPERM,errno.EXDEV,errno.EACCES):
                raise
    # Android Python may omit os.link. Exclusive creation protects existing
    # outputs. Copy the finished temporary file in bounded chunks; an abrupt
    # process kill can leave a partial new file but never replace an old one.
    try:
        dest=Path(path).open("xb")
    except FileExistsError:
        raise ValueError("Output already exists") from None
    try:
        with dest,Path(tmp).open("rb") as source:
            shutil.copyfileobj(source,dest,length=1024*1024)
            dest.flush()
    except BaseException:
        Path(path).unlink(missing_ok=True)
        raise


def _exact(f,n):
    data=f.read(n)
    if len(data)!=n:raise ValueError("Truncated RGBE data")
    return data


def _row(f,w):
    head=_exact(f,4)
    if 8<=w<=32767 and head[:2]==b"\x02\x02" and not head[2]&128:
        if (head[2]<<8|head[3])!=w:raise ValueError("Invalid RGBE scanline width")
        row=np.empty((w,4),np.uint8)
        for c in range(4):
            x=0
            while x<w:
                n=_exact(f,1)[0]
                if n==0:raise ValueError("Invalid zero RGBE packet")
                if n>128:
                    n-=128
                    if x+n>w:raise ValueError("RGBE run exceeds scanline")
                    row[x:x+n,c]=_exact(f,1)[0]
                else:
                    if x+n>w:raise ValueError("RGBE literal exceeds scanline")
                    row[x:x+n,c]=np.frombuffer(_exact(f,n),np.uint8)
                x+=n
        return row
    # Legacy flat scanlines, including old-style repeated pixel packets.
    row=np.empty((w,4),np.uint8)
    x=0;shift=0
    while x<w:
        p=head if x==0 else _exact(f,4)
        if p[:3]==b"\x01\x01\x01":
            if not x or shift>24:raise ValueError("Invalid legacy RGBE repeat")
            n=p[3]<<shift
            if n<1 or x+n>w:raise ValueError("Invalid legacy RGBE repeat length")
            row[x:x+n]=row[x-1];x+=n;shift+=8
        else:
            row[x]=np.frombuffer(p,np.uint8);x+=1;shift=0
    return row


def read(path,store=None):
    with Path(path).open("rb") as f:
        if f.readline(1024).rstrip() not in (b"#?RADIANCE",b"#?RGBE"):
            raise ValueError("Not a Radiance RGBE file")
        fmt=None
        for _ in range(128):
            line=f.readline(4096)
            if not line:raise ValueError("Incomplete RGBE header")
            if not line.strip():break
            if line.startswith(b"FORMAT="):fmt=line.strip().split(b"=",1)[1]
        else:raise ValueError("RGBE header too long")
        if fmt!=b"32-bit_rle_rgbe":raise ValueError("Unsupported Radiance format")
        parts=f.readline(256).split()
        if len(parts)!=4 or parts[0]!=b"-Y" or parts[2]!=b"+X":
            raise ValueError("Unsupported RGBE orientation")
        h,w=int(parts[1]),int(parts[3])
        if min(h,w)<1 or h*w>200_000_000:raise ValueError("Invalid RGBE dimensions")
        out=store.array((h,w,3),np.float32) if store else np.empty((h,w,3),np.float32)
        for y in range(h):
            progress.update('Decode HDR scanlines',y,h,'Radiance RGBE')
            row=_row(f,w)
            exponent=row[:,3].astype(np.int32)
            values=np.ldexp(row[:,:3].astype(np.float32),(exponent-136)[:,None])
            values[exponent==0]=0
            out[y]=values[:,::-1]
        return out
