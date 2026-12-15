"""Display-only tone mapping; preserve the scene-linear master."""
import numpy as np

COEFF=np.array([.0722,.7152,.2126],np.float32)

def exposure_key(image,mask=None):
    h,w=image.shape[:2]
    step=max(1,int(np.ceil(np.sqrt(h*w/250000))))
    lum=image[::step,::step]@COEFF
    good=np.isfinite(lum)&(lum>0)
    if mask is not None:good &= mask[::step,::step]
    return max(float(np.median(lum[good])) if good.any() else 1.,1e-8)

def encode(block,key,ev=0.,bits=16):
    """Map median luminance to 18% linear; smooth highlight shoulder.

    Compress out-of-gamut colors toward equal-luminance neutral rather than
    clipping individual channels, which changes their hue.
    """
    x=np.maximum(block,0)
    lum=x@COEFF
    scale=(.18/.82)*2.**ev/key
    mapped=lum*scale/(1+lum*scale)
    rgb=x*(scale/(1+lum*scale))[...,None]
    peak=rgb.max(axis=2)
    mix=np.minimum(1.,(1-mapped)/np.maximum(peak-mapped,1e-8))
    rgb=mapped[...,None]+(rgb-mapped[...,None])*mix[...,None]
    rgb=np.clip(rgb,0,1)
    srgb=np.where(rgb<=.0031308,12.92*rgb,1.055*rgb**(1/2.4)-.055)
    return np.round(np.clip(srgb,0,1)*((1<<bits)-1)).astype(np.uint8 if bits==8 else np.uint16)
