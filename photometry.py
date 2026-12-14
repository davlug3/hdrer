"""Approximate sRGB photometry; not a calibrated camera response."""
import cv2 as cv
import numpy as np


def srgb_lut():
    x=np.maximum(np.arange(256,dtype=np.float32)/255.,1./255.)
    y=np.where(x<=.04045,x/12.92,((x+.055)/1.055)**2.4)
    return np.repeat(y[:,None,None],3,axis=2).astype(np.float32)


def exposure_delta(source,target,valid):
    """Estimate log2(source exposure / target exposure) from static pixels."""
    if source.shape!=target.shape or valid.shape!=source.shape[:2]:
        raise ValueError("Mismatched photometric samples")
    stride=max(1,int(np.sqrt(valid.size/200000)))
    a=source[::stride,::stride]
    b=target[::stride,::stride]
    mask=valid[::stride,::stride] & np.all((a>20)&(a<235)&(b>20)&(b<235),axis=2)
    if np.count_nonzero(mask)<256:
        raise ValueError("Insufficient common unsaturated pixels for exposure inference")
    lut=srgb_lut()[:,0,0]
    ratios=np.log2(lut[a[mask]]/lut[b[mask]])
    values=np.median(ratios,axis=1)
    chroma=np.max(ratios,axis=1)-np.min(ratios,axis=1)
    values=values[chroma<.6]
    if len(values)<256:
        raise ValueError("Inconsistent color response")
    center=float(np.median(values))
    residual=np.abs(values-center)
    if float(np.median(residual))>.35 or float(np.mean(residual<.55))<.65:
        raise ValueError("Inconsistent exposure ratio; motion or nonlinear processing")
    return center,{"samples":int(len(values)),"mad_stops":float(np.median(residual))}


def graph_exposures(n,edges):
    """Weighted least squares, edge (i,j,delta,weight) means log_i-log_j=delta."""
    if n<1:
        raise ValueError("No exposures")
    if n==1:
        return np.zeros(1),0.
    rows=[]; values=[]
    for i,j,d,w in edges:
        row=np.zeros(n)
        row[i]=1; row[j]=-1
        weight=np.sqrt(max(float(w),1e-9))
        rows.append(row[1:]*weight)
        values.append(d*weight)
    if not rows:
        raise ValueError("No photometric connection between panorama views")
    result,_,rank,_=np.linalg.lstsq(np.asarray(rows),np.asarray(values),rcond=None)
    if rank<n-1:
        raise ValueError("Disconnected exposure graph")
    logs=np.r_[0.,result]
    residual=max(abs(float(logs[i]-logs[j]-d)) for i,j,d,w in edges)
    if residual>.75:
        raise ValueError("Inconsistent exposure graph; incompatible camera processing")
    return logs,float(residual)
