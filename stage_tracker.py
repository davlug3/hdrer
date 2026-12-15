"""Describe actual processing transitions independently of estimated percentages."""
import os
import re

ANGLE=re.compile(r"^Angle (\d+) of (\d+)$")
FRAME=re.compile(r"^Frame (\d+) of (\d+)$")


def plan(task,workflow,mode):
    if task=="analyze":
        return [("inspect","Inspect photos"),("thumbnails","Generate thumbnails")]
    if task=="export":
        return [("read","Read master"),("prepare","Prepare export"),("write","Write export")]
    prepare={"hdr_merge":"Merge HDR angle","hdr_stitch":"Merge HDR angles",
             "raw_auto":"Merge HDR angles","stack_merge":"Merge photo stacks",
             "photo_stitch":"Prepare source views"}.get(workflow,"Prepare / merge views")
    return [("inspect","Inspect source photos"),("angles",prepare),
            ("geometry","Solve panorama geometry"),("blend","Blend panorama"),
            ("write","Write master image"),("finish","Generate preview and report")]


def stage_key(top):
    if top=="Retry processing":return None
    if ANGLE.fullmatch(top) or top=="Prepare source views":return "angles"
    if top=="Solve panorama geometry":return "geometry"
    if top in ("Blend panorama","Project and blend panorama"):return "blend"
    if top in ("Write HDR master","Crop and encode SDR result","Write export file"):return "write"
    if top=="Generate preview and report":return "finish"
    if top in ("Generate thumbnails","Develop RAW thumbnails"):return "thumbnails"
    if top=="Read master image":return "read"
    if top in ("Tone map export","Adjust SDR exposure"):return "prepare"
    if top=="Copy HDR master":return "write"
    if top in ("Inspect imported photos","Inspect source photos","Develop RAW images","Group viewing angles"):return "inspect"
    return None


def angle_plan(workflow,mode):
    stack=workflow=="stack_merge"
    raw=mode=="raw" and not stack
    items=["Load source frames",
           "Match features and choose reference" if raw else "Choose reference and match features",
           "Align stack frames" if stack else "Align RAW exposure frames" if raw else "Align exposure frames"]
    if not raw and not stack:items.append("Calibrate camera response")
    items.extend(["Merge repeated observations" if stack else "Merge linear RAW radiance" if raw else "Merge scene-linear HDR",
                  "Save merged angle" if raw or stack else "Save angle and extract panorama features"])
    return items


class Tracker:
    def __init__(self):
        self.reset()
        self.attempt=1

    def reset(self):
        self.seen=set()
        self.current=None
        self.angle=None
        self.angle_seen=set()
        self.angle_step=None
        self.reused=False

    def restart(self):
        self.reset()
        self.attempt+=1

    def describe(self,trail,operation):
        task=os.environ.get("HDRER_TASK","render")
        workflow=os.environ.get("HDRER_WORKFLOW","")
        mode=os.environ.get("HDRER_MODE","jpeg")
        entries=plan(task,workflow,mode)
        ids=[key for key,_ in entries]
        top=trail[0] if trail else ""
        key=stage_key(top)
        if key in ids:
            self.current=key
            self.seen.add(key)
        index=ids.index(self.current) if self.current in ids else -1
        stages=[{"label":label,"state":("active" if k==index else
                 "complete" if k<index and id_ in self.seen else
                 "skipped" if k<index else "pending")}
                for k,(id_,label) in enumerate(entries)]
        m=ANGLE.fullmatch(top)
        angle=frame=None
        steps=[]
        if m:
            number,total=map(int,m.groups())
            if self.angle!=number:
                self.angle=number;self.angle_seen=set();self.angle_step=None;self.reused=False
            angle={"current":number,"total":total,"completed":number-1}
            if operation=="Reuse completed checkpoint":self.reused=True
            labels=angle_plan(workflow,mode)
            sub=trail[1] if len(trail)>1 else None
            if sub in labels:
                self.angle_step=labels.index(sub);self.angle_seen.add(sub)
            if self.reused and self.angle_step is None:
                angle["reused"]=True
                steps=[{"label":label,"state":"reused" if k<len(labels)-1 else "pending"} for k,label in enumerate(labels)]
            else:
                angle["reused"]=self.reused
                active=self.angle_step if self.angle_step is not None else -1
                steps=[{"label":label,"state":("active" if k==active else
                        "complete" if k<active and label in self.angle_seen else
                        "reused" if k<active and self.reused else
                        "skipped" if k<active else "pending")}
                       for k,label in enumerate(labels)]
            if len(trail)>2 and (fm:=FRAME.fullmatch(trail[2])):
                a,b=map(int,fm.groups());frame={"current":a,"total":b,"completed":a-1}
        return {"attempt":self.attempt,"current":index+1 if index>=0 else None,
                "total":len(entries),"stages":stages,"angle":angle,"frame":frame,
                "steps":steps,"current_step":self.angle_step+1 if angle and self.angle_step is not None else None}
