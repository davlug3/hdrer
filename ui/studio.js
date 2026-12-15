"use strict";
const $=id=>document.getElementById(id);
let requestEpoch=0;
let project=null, info=null, assignments=[], groupCount=0, revision="", screen="import", uploading=false, polling=false, changing=false, previewKey="";
const active=new Set(["analyzing","rendering","exporting"]);
function node(tag,text,cls){let n=document.createElement(tag);if(text!==undefined)n.textContent=text;if(cls)n.className=cls;return n;}
async function api(route,data,options={}){
  let r=await fetch("api/"+route,data===undefined?{cache:"no-store"}:{method:"POST",headers:{"Content-Type":"application/json"},body:JSON.stringify(data),...options});
  let v=await r.json();if(!r.ok)throw Error(v.error||"Request failed");return v;
}
function error(e){$("error").textContent=e.message||String(e);$("error").hidden=false;}
function clearError(){$("error").hidden=true;}
function validateField(id,allowZero=false){
 const field=$(id),n=Number(field.value);
 field.setCustomValidity("");
 if(!field.value.trim()||!Number.isFinite(n)||(allowZero?n<0:n<=0)){
   field.setCustomValidity(allowZero?"Enter a number of zero or greater.":"Enter a positive number.");
 }
 const valid=field.checkValidity();field.setAttribute("aria-invalid",String(!valid));
 if(!valid){field.reportValidity();field.focus();}
 return valid;
}
function validateFocalFields(){
 const source=$("focalsource").value;
 if(source==="auto")return true;
 $("focalpanel").open=true;
 if(source==="measured-target"){
   if(!validateField("targetsize"))return false;
   if(calSamples.length<3){$("calresult").textContent="Add at least three measurements before saving.";return false;}
   return true;
 }
 if(!validateField("focalvalue"))return false;
 if(source==="physical-mm")return validateField("sensordiagonal");
 if(source==="pixels")return validateField("focalwidth")&&validateField("focalheight");
 return true;
}
for(const field of document.querySelectorAll('input[type="number"]')){
 field.addEventListener("input",()=>{field.setCustomValidity("");field.removeAttribute("aria-invalid");});
}
if(typeof ResizeObserver!=="undefined"){
 new ResizeObserver(entries=>{
   const header=entries[0].target;
   const offset=getComputedStyle(header).position==="sticky"?Math.ceil(header.getBoundingClientRect().height):0;
   document.documentElement.style.setProperty("--header-offset",offset+"px");
 }).observe(document.querySelector(".topbar"));
}
function show(step){
 if(step!=="settings"&&screen==="settings")stopCalibrationDevices();screen=step;document.body.dataset.screen=step;$("persistentprogress").hidden=step!=="task";for(let id of ["import","review","settings","task","result"])$(id).hidden=id!==step;
 for(let b of document.querySelectorAll("#steps button")){b.classList.toggle("active",b.dataset.step===step);if(b.dataset.step===step)b.setAttribute("aria-current","step");else b.removeAttribute("aria-current");b.disabled=!info||active.has(info.status)||uploading||!allowed(b.dataset.step);}
}
function allowed(step){
 if(!info)return step==="import";
 if(step==="import")return info.status==="import"||(!info.analysis&&!active.has(info.status));
 if(step==="review"||step==="settings")return !!info.analysis;
 if(step==="result")return info.artifacts?.some(f=>f==="panorama.hdr"||f==="stitched.png");
 return false;
}
function routeFile(name,download=false){return "api/"+project+"/"+(download?"download":"file")+"/"+encodeURIComponent(name);}
function settings(){return {mode:$("mode").value,workflow:$("workflow").value,stack_purpose:$("stackpurpose").value,crop:$("crop").checked,diagnostic_angle:$("diagnostic-options").hidden?0:Number($("diagnostic-angle").value),quality:$("quality").value,projection:$("projection").value,mp:Number($("mp").value),partial:$("partial").checked,fit_output:$("fitoutput").checked&&!$("fitoutputrow").hidden,performance:$("performance").value,focal:focalPayload()};}
function fillSettings(s){
 $("mode").value=s.mode;$("workflow").value=s.workflow==="denoise"?"stack_merge":s.workflow||"auto";$("stackpurpose").value=s.stack_purpose||(s.workflow==="denoise"?"noise_reduce":"auto");$("crop").checked=s.crop!==false;$("quality").value=s.quality;$("projection").value=s.projection;$("mp").value=s.mp;$("partial").checked=s.partial;$("fitoutput").checked=!!s.fit_output;$("performance").value=s.performance||"adaptive";fillFocal(s.focal);$("diagnostic-angle").dataset.initial=String(s.diagnostic_angle||0);
 $("quality").disabled=s.mode==="raw";
 $("modehint").textContent=s.mode==="raw"?"RAW rendering uses its own automatic grouping and quality pipeline. Completed-angle resume and editable groups apply to JPEG/PNG projects.":"Strict HDR mode requires compatible EXIF exposure metadata.";
}
let calSamples=[],calImage=null,calPoints=[],calSequence=0,calPose=null,calSource="manual";
let motionEnabled=false,motionEpoch=0,motionOrientation=null,motionReference=null,motionHistory=[],motionTimer=null,calStream=null,cameraEpoch=0;
function orientationQuaternion(a,b,c){
 const rad=Math.PI/360;
 const A=a*rad,B=b*rad,C=c*rad;
 const ca=Math.cos(A),sa=Math.sin(A),cb=Math.cos(B),sb=Math.sin(B),cc=Math.cos(C),sc=Math.sin(C);
 // DeviceOrientation intrinsic Z-X-Y rotations.
 return [ca*cb*cc-sa*sb*sc,ca*sb*cc-sa*cb*sc,ca*cb*sc+sa*sb*cc,sa*cb*cc+ca*sb*sc];
}
function orientationEvent(e){
 if(![e.alpha,e.beta,e.gamma].every(Number.isFinite))return;
 motionOrientation={q:orientationQuaternion(e.alpha,e.beta,e.gamma),time:performance.now()};
}
function motionEvent(e){
 const r=e.rotationRate,a=e.acceleration;
 const rate=r&&[r.alpha,r.beta,r.gamma].every(Number.isFinite)?Math.hypot(r.alpha,r.beta,r.gamma):null;
 const accel=a&&[a.x,a.y,a.z].every(Number.isFinite)?Math.hypot(a.x,a.y,a.z):null;
 const now=performance.now();
 motionHistory.push({time:now,rate,accel});motionHistory=motionHistory.filter(s=>now-s.time<=750).slice(-100);
}
function sensorSnapshot(){
 if(!motionEnabled)return null;
 const now=performance.now();
 const o=motionOrientation&&now-motionOrientation.time<750?motionOrientation:null;
 const drift=o&&motionReference?2*Math.acos(Math.min(1,Math.abs(o.q.reduce((sum,v,i)=>sum+v*motionReference[i],0))))*180/Math.PI:null;
 const recent=motionHistory.filter(s=>now-s.time<=500);
 const rates=recent.filter(s=>s.rate!==null).map(s=>s.rate);
 const accels=recent.filter(s=>s.accel!==null).map(s=>s.accel);
 const rate=rates.length>=2?Math.max(...rates):null;
 const accel=accels.length>=2?Math.max(...accels):null;
 if(drift===null&&rate===null&&accel===null)return null;
 return {orientation_drift_deg:drift,rotation_rate_deg_s:rate,linear_accel_m_s2:accel};
}
function updateMotion(){
 const p=sensorSnapshot();
 $("motionreference").disabled=!motionEnabled||!motionOrientation||performance.now()-motionOrientation.time>=750;
 const display=(n,unit)=>Number.isFinite(n)?n.toFixed(1)+" "+unit:"—";
 $("motiontilt").textContent=display(p?.orientation_drift_deg,"°");
 $("motionrate").textContent=display(p?.rotation_rate_deg_s,"°/s");
 $("motionaccel").textContent=display(p?.linear_accel_m_s2,"m/s²");
 const warn=p&&(p.orientation_drift_deg>3||p.rotation_rate_deg_s>8||p.linear_accel_m_s2>.5);
 $("motionstatus").dataset.warning=String(!!warn);
 $("motionstatus").textContent=!motionEnabled?"Sensors are off. Imported photos have no synchronized motion data.":warn?"Hold still and match the aligned reference before capturing.":!p&&!motionOrientation?"Waiting for motion readings. Your browser or device may restrict sensor access.":!motionReference?"Align the camera with the target, then set the reference.":p?"Live motion guidance; unavailable readings are shown as —.":"Reference set; waiting for fresh readings.";
}
function stopMotion(){
 motionEpoch++;motionEnabled=false;window.removeEventListener("deviceorientation",orientationEvent);window.removeEventListener("devicemotion",motionEvent);
 if(motionTimer!==null)clearInterval(motionTimer);motionTimer=null;
 motionOrientation=null;motionReference=null;motionHistory=[];
 $("motionenable").textContent="Enable motion sensors";updateMotion();
}
function stopCamera(){
 cameraEpoch++;if(calStream)for(const track of calStream.getTracks())track.stop();
 calStream=null;$("calvideo").srcObject=null;$("calvideo").hidden=true;$("calcapture").disabled=true;$("calcamera").textContent="Open rear camera";
}
function stopCalibrationDevices(){stopCamera();stopMotion();}
$("motionenable").onclick=async()=>{
 if(motionEnabled){stopMotion();return;}
 const epoch=++motionEpoch;
 try{
   if(!window.DeviceOrientationEvent&&!window.DeviceMotionEvent)throw Error("Motion sensors are unavailable in this browser.");
   const requested=[window.DeviceOrientationEvent,window.DeviceMotionEvent].filter(Boolean).map(T=>typeof T.requestPermission==="function"?T.requestPermission():"granted");
   const permissions=await Promise.allSettled(requested);
   if(epoch!==motionEpoch)return;
   if(!permissions.some(p=>p.status==="fulfilled"&&p.value==="granted"))throw Error("Motion sensor permission was denied.");
   motionEnabled=true;window.addEventListener("deviceorientation",orientationEvent);window.addEventListener("devicemotion",motionEvent);
   $("motionenable").textContent="Disable motion sensors";motionTimer=setInterval(updateMotion,250);updateMotion();
 }catch(e){if(epoch===motionEpoch)$("motionstatus").textContent=e.message;}
};
$("motionreference").onclick=()=>{
 if(calSamples.some(s=>s.motion?.orientation_drift_deg!=null)){ $("motionstatus").textContent="Remove existing motion-tagged measurements before changing the reference.";return; }
 if(motionOrientation&&performance.now()-motionOrientation.time<750){motionReference=motionOrientation.q.slice();updateMotion();}
};
$("calcamera").onclick=async()=>{
 if(calStream){stopCamera();return;}
 const epoch=++cameraEpoch;
 try{
   if(!navigator.mediaDevices?.getUserMedia)throw Error("Browser camera access is unavailable. Import a photo instead.");
   $("calstatus").textContent="Requesting camera access…";
   const stream=await navigator.mediaDevices.getUserMedia({audio:false,video:{facingMode:{ideal:"environment"},width:{ideal:1920},height:{ideal:1440}}});
   if(epoch!==cameraEpoch){stream.getTracks().forEach(t=>t.stop());return;}
   calStream=stream;const video=$("calvideo");video.srcObject=stream;video.hidden=false;
   await video.play();
   if(epoch!==cameraEpoch)return;
   $("calcapture").disabled=false;$("calcamera").textContent="Close camera";
   $("calstatus").textContent="Align the target, hold steady, and capture a measurement frame.";
 }catch(e){if(epoch===cameraEpoch){stopCamera();$("calstatus").textContent=e.message+" You can import an external photo instead.";}}
};
$("calcapture").onclick=()=>{
 const video=$("calvideo"),w=video.videoWidth,h=video.videoHeight;
 if(!calStream||!w||!h)return;
 calSequence++;calPoints=[];calPose=sensorSnapshot();calSource="browser-camera";
 const scale=Math.min(1,1600/Math.max(w,h));calImage=document.createElement("canvas");
 calImage.width=Math.max(1,Math.round(w*scale));calImage.height=Math.max(1,Math.round(h*scale));
 calImage.getContext("2d").drawImage(video,0,0,calImage.width,calImage.height);
 $("calcanvas").width=calImage.width;$("calcanvas").height=calImage.height;
 $("calwidth").value=w;$("calheight").value=h;$("calspan").value="";$("calphoto").value="";
 calDraw();$("calstatus").textContent="Frame captured"+(calPose?" with synchronized motion readings":" (motion unavailable)")+". Tap the two target endpoints.";
};
document.addEventListener("visibilitychange",()=>{if(document.hidden)stopCalibrationDevices();});
window.addEventListener("pagehide",stopCalibrationDevices);
$("calmotionpanel").addEventListener("toggle",()=>{if(!$("calmotionpanel").open)stopCalibrationDevices();});
function focalPayload(){
 const source=$("focalsource").value;
 if(source==="auto")return {source};
 if(source==="measured-target")return {source,object_mm:Number($("targetsize").value),distance_mode:$("caldistancemode").value,samples:calSamples.map(s=>({...s}))};
 return {source,value:Number($("focalvalue").value),sensor_diagonal_mm:Number($("sensordiagonal").value),width:Number($("focalwidth").value),height:Number($("focalheight").value)};
}
function focalUI(){
 const source=$("focalsource").value;
 $("focalmanual").hidden=["auto","measured-target"].includes(source);
 $("focalcalibration").hidden=source!=="measured-target";
 $("focalsensor").hidden=source!=="physical-mm";
 $("focaldimensions").hidden=source!=="pixels";
 $("focalvaluelabel").textContent=source==="pixels"?"Focal length (px)":source==="physical-mm"?"Physical lens focal length (mm)":"35 mm-equivalent focal length (mm)";
}
function calDraw(){
 const canvas=$("calcanvas");
 canvas.hidden=!calImage;
 if(!calImage)return;
 const ctx=canvas.getContext("2d");
 ctx.clearRect(0,0,canvas.width,canvas.height);
 ctx.drawImage(calImage,0,0);
 ctx.strokeStyle="#ffd180";ctx.fillStyle="#ffd180";ctx.lineWidth=3;
 for(const [x,y] of calPoints){ctx.beginPath();ctx.arc(x,y,6,0,2*Math.PI);ctx.fill();}
 if(calPoints.length===2){
   ctx.beginPath();ctx.moveTo(...calPoints[0]);ctx.lineTo(...calPoints[1]);ctx.stroke();
 }
}
function clearCalPhoto(){
 calSequence++;calImage=null;calPoints=[];calPose=null;calSource="manual";
 $("calphoto").value="";$("calcanvas").hidden=true;
 for(const id of ["caldistance","calwidth","calheight","calspan"])$(id).value="";
 $("calstatus").textContent="Choose a photo, then tap its two endpoints. Or enter pixel measurements below.";
}
function calDepthUI(){const relative=$("caldistancemode").value==="relative";$("caldistancelabel").textContent=relative?"Z displacement from first photo (mm)":"Distance to target (mm)";$("caldepthhint").textContent=relative?"Start at 0 mm, move directly away from the target, and record cumulative movement.":"Measure from the same lens reference point each time.";$("caldistancemode").disabled=calSamples.length>0;}
$("caldistancemode").onchange=calDepthUI;
function calList(){
 calDepthUI();
 const list=$("calsamples");list.replaceChildren(...calSamples.map((s,i)=>{
   const li=node("li");li.append(node("span",s.distance_mm+" mm · "+s.span_px.toFixed(1)+" px · "+s.width+" × "+s.height+(s.motion?" · motion recorded":"")));
   const b=node("button","Remove");b.type="button";b.setAttribute("aria-label","Remove measurement "+(i+1));b.onclick=()=>{calSamples.splice(i,1);calList();$("calresult").textContent="Measurements changed. Estimate again.";};li.append(b);return li;
 }));
 $("calestimate").disabled=calSamples.length<3;
}
function formatFocal(result){
 if(!result||result.source==="auto")return "Automatic focal estimation.";
 return result.equivalent_mm.toFixed(2)+" mm (35 mm equivalent) · focal / image diagonal "+result.ratio.toFixed(5)+(result.source==="measured-target"?"\nDistance-fit RMS: "+result.rms_mm.toFixed(2)+" mm; nearest estimated depth: "+result.nearest_distance_mm.toFixed(0)+" mm; max relative residual: "+(100*result.max_relative_error).toFixed(1)+"%."+(result.motion_warnings?.length?"\n"+result.motion_warnings.join("\n"):""):"");
}
function fillFocal(f){
 stopCalibrationDevices();
 f=f||{source:"auto"};
 clearCalPhoto();
 $("focalsource").value=f.source||"auto";
 $("focalvalue").value=f.value??"";$("sensordiagonal").value=f.sensor_diagonal_mm??"";
 $("focalwidth").value=f.width??"";$("focalheight").value=f.height??"";
 $("targetsize").value=f.object_mm??"";
 $("caldistancemode").value=f.distance_mode||"absolute";
 calSamples=(f.samples||[]).map(s=>({...s}));calDepthUI();
 calList();focalUI();
 $("calresult").textContent=f.source==="measured-target"?formatFocal(f):"Add at least three measurements.";
 $("focalsaved").textContent=formatFocal(f);
}
$("focalsource").onchange=()=>{if($("focalsource").value!=="measured-target")stopCalibrationDevices();focalUI();};
$("focalpanel").addEventListener("toggle",()=>{if(!$("focalpanel").open)stopCalibrationDevices();});
$("calphoto").onchange=async()=>{
 const file=$("calphoto").files[0];if(!file)return;stopCamera();
 const seq=++calSequence;calImage=null;calPoints=[];calPose=null;calSource="imported";$("calcanvas").hidden=true;
 $("calspan").value="";$("calstatus").textContent="Reading photo…";
 try{
   if(file.size>64*1024**2)throw Error("Choose a JPEG or PNG smaller than 64 MiB.");
   const bitmap=await createImageBitmap(file);
   try{
     if(seq!==calSequence)return;
     const w=bitmap.width,h=bitmap.height;
     if(w<1||h<1)throw Error("Invalid image dimensions");
     const scale=Math.min(1,1600/Math.max(w,h));
     calImage=document.createElement("canvas");calImage.width=Math.max(1,Math.round(w*scale));calImage.height=Math.max(1,Math.round(h*scale));
     calImage.getContext("2d").drawImage(bitmap,0,0,calImage.width,calImage.height);
     $("calcanvas").width=calImage.width;$("calcanvas").height=calImage.height;
     $("calwidth").value=w;$("calheight").value=h;
     calDraw();$("calstatus").textContent="Tap the first endpoint, then the second endpoint of the same known segment.";
   }finally{bitmap.close();}
 }catch(e){if(seq===calSequence){$("calstatus").textContent=e.message+" Enter image dimensions and pixel span manually if needed.";}}
};
$("calcanvas").onclick=e=>{
 if(!calImage)return;const canvas=$("calcanvas"),r=canvas.getBoundingClientRect();
 const x=(e.clientX-r.left)*canvas.width/r.width,y=(e.clientY-r.top)*canvas.height/r.height;
 if(calPoints.length===2)calPoints=[];
 calPoints.push([x,y]);calDraw();
 if(calPoints.length===2){
   const dx=(calPoints[1][0]-calPoints[0][0])*Number($("calwidth").value)/canvas.width;
   const dy=(calPoints[1][1]-calPoints[0][1])*Number($("calheight").value)/canvas.height;
   $("calspan").value=Math.hypot(dx,dy).toFixed(2);$("calstatus").textContent="Endpoints measured. Enter the target distance and add this measurement.";
 }else $("calstatus").textContent="Tap the second endpoint.";
};
$("calclear").onclick=()=>{calPoints=[];$("calspan").value="";calDraw();$("calstatus").textContent="Tap the two endpoints again or enter pixel span manually.";};
$("caladd").onclick=()=>{
 if(!validateField("caldistance",$("caldistancemode").value==="relative")||!validateField("calwidth")||!validateField("calheight")||!validateField("calspan"))return;
 const s={distance_mm:Number($("caldistance").value),width:Number($("calwidth").value),height:Number($("calheight").value),span_px:Number($("calspan").value)};
 if($("caldistance").value===""||!Number.isFinite(s.distance_mm)||s.distance_mm<0||($("caldistancemode").value==="absolute"&&s.distance_mm===0)||![s.width,s.height,s.span_px].every(v=>Number.isFinite(v)&&v>0)){ $("calresult").textContent="Enter a valid depth, positive image dimensions and measured span.";return; }
 if(calSamples.length>=20){$("calresult").textContent="Maximum 20 measurements.";return;}
 s.capture_source=calSource;if(calPose)s.motion={...calPose};calSamples.push(s);calList();clearCalPhoto();$("calresult").textContent="Added measurement "+calSamples.length+". "+(calSamples.length>=3?"Estimate focal length or add more samples.":"Add another depth.");
};
$("calestimate").onclick=async()=>{
 if(!validateFocalFields())return;
 $("calestimate").disabled=true;try{
 const result=await action("calibrate-focal",{object_mm:Number($("targetsize").value),samples:calSamples,distance_mode:$("caldistancemode").value});
 if(result)$("calresult").textContent=formatFocal(result);
 }finally{calList();}
};
$("focalsave").onclick=async()=>{
 if(!validateFocalFields())return;
 $("focalsave").disabled=true;try{
 const result=await action("save-focal",{focal:focalPayload()});
 if(result?.focal){if(info)info.settings.focal=result.focal;$("focalsaved").textContent="Saved · "+formatFocal(result.focal);}
 }finally{$("focalsave").disabled=false;}
};
async function projects(){
 let list=await api("projects");let select=$("projects");select.replaceChildren(new Option("Choose a project",""));
 for(let p of list)select.append(new Option(p.name+" · "+p.status,p.id));select.value=project||"";
}
async function openProject(id){
 if(!id||uploading||changing)return;clearError();$("cleanupstatus").textContent="";project=id;info=null;revision="";previewKey="";let data=await api(id);if(project!==id)return;
 fillSettings(data.settings);renderInfo(data,true);await projects();
}
function workflowUI(){
 let selected=$("workflow").value;
 let raw=$("mode").value==="raw";
 const groups=info?.analysis&&!raw?currentGroups():null;
 for(let option of $("workflow").options){option.disabled=(raw&&option.value==="photo_stitch")||(!raw&&groups!==null&&((option.value==="hdr_merge"&&(groups.length!==1||groups[0].length<2))||(option.value==="hdr_stitch"&&groups.length<2)||(option.value==="stack_merge"&&!groups.some(g=>g.length>1))));}
 if(!raw&&$("workflow").selectedOptions[0]?.disabled){$("workflow").value="auto";selected="auto";}
 if(raw&&selected==="photo_stitch"){$("workflow").value="auto";selected="auto";}
 let suggestion=info?.analysis?.suggestion;
 if(groups!==null&&JSON.stringify(groups)!==JSON.stringify(info.review||info.analysis.groups)){suggestion=null;}
 let resolved=selected==="auto"?suggestion?.workflow:selected;
 const labels={photo_stitch:"Photo Stitching",hdr_merge:"HDR Merge",hdr_stitch:"HDR Stitching",stack_merge:"Stack Merge"};
 const help={photo_stitch:"Combine ordinary overlapping photographs, with no exposure metadata required.",hdr_merge:"Merge different exposures of one viewing angle.",hdr_stitch:"Combine exposure brackets across multiple angles.",stack_merge:"Combine repeated photos to reduce noise or remove transient foregrounds. Each angle is aligned and merged before stitching. Supports JPEG/PNG and RAW."};
 $("workflowhint").textContent=selected==="auto"?(suggestion?.workflow?"Suggested: "+labels[resolved]+". "+suggestion.reason:suggestion?.reason||"The engine will inspect the angle groups."):(help[selected]||"");
 $("stackpurposerow").hidden=resolved!=="stack_merge";
 const purposeHints={auto:"Uses majority agreement and preserves the reference where uncertain. May remove transient subjects.",noise_reduce:"Reduces random noise, keeping moving subjects from the reference frame.",remove_people:"Uses a consistent background seen in multiple photos. Capture at least three frames; more is better.",clean_plate:"Requires stronger agreement between photos. Where the background cannot be recovered, the reference photo is retained."};
 $("stackhint").textContent=purposeHints[$("stackpurpose").value]||"";
 $("projectionrow").hidden=resolved==="hdr_merge"||(resolved==="stack_merge"&&!raw&&(info?.review||info?.analysis?.groups||[]).length===1);
 $("croprow").hidden=false;
 $("diagnostic-options").hidden=raw||!["hdr_merge","hdr_stitch"].includes(resolved);
 $("manual-start-row").hidden=raw||!["hdr_merge","hdr_stitch"].includes(resolved);
 const diag=$("diagnostic-angle"),old=diag.dataset.initial??diag.value;
 delete diag.dataset.initial;
 if(diag.options.length!==(groups?.length||0)+1){diag.replaceChildren(new Option("Off (normal rendering)","0"));for(let i=1;i<=(groups?.length||0);i++)diag.append(new Option("Angle "+i+" · "+groups[i-1].length+" photos",String(i)));}
 diag.value=Array.from(diag.options).some(o=>o.value===old)?old:"0";
 $("fitoutputrow").hidden=raw||resolved!=="hdr_stitch"||$("projection").value!=="planar";
 $("quality").disabled=raw&&resolved!=="stack_merge";
 $("modehint").textContent=raw?(resolved==="stack_merge"?"RAW stacks require compatible camera settings and exposure metadata. Each angle is merged in developed linear 16-bit data.":"RAW uses automatic bracket grouping and the native decoder."):resolved==="photo_stitch"||resolved==="stack_merge"?"SDR output · no HDR reconstruction or required EXIF exposure metadata.":"HDR requires compatible exposure metadata in strict mode.";
}
function renderGroups(){
 let root=$("groups");root.replaceChildren();
 let a=info.analysis;if(!a)return;
 $("summary").replaceChildren(node("span",a.images.length+" photos","stat"),node("span",a.groups.length?groupCount+" angle groups":"RAW inventory","stat"));
 let raw=info.settings.mode==="raw";$("addgroup").hidden=raw;$("savegroups").hidden=raw;
 $("warnings").replaceChildren();
 let warnings=[...a.warnings||[]];if(a.ambiguous?.length)warnings.unshift(a.ambiguous.length+" ambiguous matches — review groups before rendering.");
 if(a.rejected?.length)warnings.unshift(a.rejected.length+" unreadable photos. Rendering needs explicit partial-result permission.");
 if(a.duplicates?.length)warnings.unshift(a.duplicates.length+" exact duplicates omitted.");
 for(let warning of warnings)$("warnings").append(node("p",warning,"warning"));
 for(let g=0;g<(raw?1:groupCount);g++){
   let section=node("div",undefined,"group"), indices=a.images.map((_,i)=>i).filter(i=>raw||assignments[i]===g);
   section.append(node("h3",raw?"Imported RAW photos":"Angle "+(g+1)+" · "+indices.length+" photos"));
   let photos=node("div",undefined,"photos");
   for(let i of indices){
     let card=node("div",undefined,"photo"),im=node("img");im.loading="lazy";im.src="api/"+project+"/thumb/"+i;im.alt=info.names?.[a.images[i]]||a.images[i];card.append(im,node("small",im.alt));
     let ex=a.metadata[i].exposure,t=ex.shutter_seconds;
     card.append(node("small",t?(t<1?"1/"+Math.round(1/t):t)+" s · ISO "+(ex.iso??"?")+" · f/"+(ex.f_number??"?"):"Exposure metadata unavailable"));
     if(!raw){let sel=node("select");sel.setAttribute("aria-label","Angle for "+im.alt);for(let j=0;j<groupCount;j++)sel.append(new Option("Angle "+(j+1),j));sel.value=g;sel.onchange=()=>{assignments[i]=Number(sel.value);renderGroups();workflowUI();};card.append(sel);}
     photos.append(card);
   }
   section.append(photos);root.append(section);
 }
}
function syncGroups(data){
 let a=data.analysis;if(!a)return;
 let key=project+":"+JSON.stringify(a.metadata.map(r=>r.sha256))+":"+JSON.stringify(data.review);
 if(key===revision)return;revision=key;let groups=data.review||a.groups;groupCount=groups.length;assignments=Array(a.images.length).fill(0);
 groups.forEach((g,i)=>g.forEach(n=>assignments[n]=i));renderGroups();
}
let diagnosticData=null,diagnosticBase="",diagnosticSerial=0,diagnosticSync=false;
function diagnosticPlot(curves){
 const canvas=$("diagnostic-plot"),ctx=canvas.getContext("2d"),w=canvas.width,h=canvas.height;
 ctx.clearRect(0,0,w,h);ctx.fillStyle="#fff";ctx.fillRect(0,0,w,h);
 const values=[...curves.calibrated,...curves.srgb].flat().filter(v=>Number.isFinite(v)&&v>0);
 if(!values.length)return;
 const norm=Math.exp(curves.calibrated[128].reduce((a,v)=>a+Math.log(v),0)/3);
 const log=v=>Math.log2(Math.max(v,1e-12)/norm);
 const lo=Math.floor(Math.min(...values.map(log))),hi=Math.ceil(Math.max(...values.map(log)));
 const x=i=>48+i/255*(w-66),y=v=>12+(hi-log(v))/Math.max(1,hi-lo)*(h-46);
 ctx.font="12px sans-serif";ctx.fillStyle="#334155";ctx.strokeStyle="#cbd5e1";
 for(let i=0;i<=4;i++){let n=lo+(hi-lo)*i/4,yy=12+(4-i)/4*(h-46);ctx.beginPath();ctx.moveTo(48,yy);ctx.lineTo(w-18,yy);ctx.stroke();ctx.fillText(n.toFixed(1),4,yy+4);}
 for(const n of [0,64,128,192,255])ctx.fillText(String(n),x(n)-8,h-12);
 for(const [rows,dashed] of [[curves.calibrated,false],[curves.srgb,true]]){
   for(let c=0;c<(dashed?1:3);c++){
     ctx.strokeStyle=dashed?"#475569":["#2563eb","#16803c","#dc2626"][c];ctx.lineWidth=2;ctx.setLineDash(dashed?[6,4]:[]);
     ctx.beginPath();rows.forEach((v,i)=>{if(i===0)ctx.moveTo(x(i),y(v[c]));else ctx.lineTo(x(i),y(v[c]));});ctx.stroke();
   }
 }
 ctx.setLineDash([]);
}
function diagnosticZoom(){
 const z=Number($("diagnostic-zoom").value)/100;
 $("diagnostic-zoom-value").textContent=Math.round(z*100)+"%";
 for(const side of ["left","right"]){const im=$("diagnostic-image-"+side);if(im.naturalWidth){im.style.width=im.naturalWidth*z+"px";im.style.height=im.naturalHeight*z+"px";}}
}
function diagnosticRender(){
 if(!diagnosticData)return;
 const region=$("diagnostic-region").value;
 const selected=["left","right"].map(side=>diagnosticData.stages.find(s=>s.id===$("diagnostic-"+side).value));
 for(let i=0;i<2;i++){
   const side=i?"right":"left",stage=selected[i],im=$("diagnostic-image-"+side),pane=$("diagnostic-pane-"+side),entry=stage?.regions?.[region];
   im.hidden=!entry;im.removeAttribute("src");
   $("diagnostic-detail-"+side).textContent=entry?[stage.detail,stage.width+" × "+stage.height+" source","x "+entry.bounds[1]+", y "+entry.bounds[0]].filter(Boolean).join(" · "):"This region was not captured.";
   pane.scrollLeft=0;pane.scrollTop=0;
   if(entry){im.onload=diagnosticZoom;im.src=diagnosticBase+encodeURIComponent(entry.file);}
 }
 $("diagnostic-space").textContent=selected[0]&&selected[1]&&selected[0].space===selected[1].space&&selected[0].space!=="source"?"Matching coordinate space; zoom and scroll are linked.":"Different coordinate spaces: use visual inspection, not pixelwise matching.";
}
for(const side of ["left","right"]){
 const pane=$("diagnostic-pane-"+side);
 pane.addEventListener("scroll",()=>{
   if(diagnosticSync)return;
   const other=$("diagnostic-pane-"+(side==="left"?"right":"left"));
   const px=pane.scrollLeft/Math.max(1,pane.scrollWidth-pane.clientWidth),py=pane.scrollTop/Math.max(1,pane.scrollHeight-pane.clientHeight);
   diagnosticSync=true;other.scrollLeft=px*Math.max(0,other.scrollWidth-other.clientWidth);other.scrollTop=py*Math.max(0,other.scrollHeight-other.clientHeight);
   requestAnimationFrame(()=>{diagnosticSync=false;});
 });
}
for(const id of ["diagnostic-region","diagnostic-left","diagnostic-right"])$(id).onchange=diagnosticRender;
$("diagnostic-zoom").oninput=diagnosticZoom;
$("diagnostic-close").onclick=()=>$("diagnostic-dialog").close();
$("diagnostic-dialog").addEventListener("close",()=>{diagnosticSerial++;diagnosticData=null;});
$("diagnostic-open").onclick=async()=>{
 if(!project||!info?.diagnostics_available)return;
 const serial=++diagnosticSerial,id=project,base="api/"+id+"/diagnostics/";
 diagnosticBase=base;diagnosticData=null;
 $("diagnostic-message").textContent="Loading diagnostic capture…";
 for(const side of ["left","right"]){$("diagnostic-"+side).replaceChildren();$("diagnostic-image-"+side).removeAttribute("src");$("diagnostic-image-"+side).hidden=true;}
 $("diagnostic-region").replaceChildren();$("diagnostic-curves").hidden=true;
 $("diagnostic-dialog").showModal();
 try{
   const res=await fetch(base+"manifest.json",{cache:"no-store"});if(!res.ok)throw Error("Diagnostic capture unavailable");
   const d=await res.json();if(serial!==diagnosticSerial||id!==project)return;
   diagnosticData=d;
   const stages=d.stages||[];if(!stages.length){$("diagnostic-message").textContent="No crops captured. "+(d.warnings||[]).join(" ");return;}
   for(const side of ["left","right"])$( "diagnostic-"+side).replaceChildren(...stages.map(s=>new Option(s.label,s.id)));
   $("diagnostic-left").value=stages.find(s=>s.id==="reference")?.id||stages[0].id;
   $("diagnostic-right").value=stages.find(s=>s.id==="merged")?.id||stages.at(-1).id;
   const regions=[...new Set(stages.flatMap(s=>Object.keys(s.regions)))];
   $("diagnostic-region").replaceChildren(...regions.map(r=>new Option(r.replaceAll("-"," "),r)));$("diagnostic-region").value=regions.includes("center")?"center":regions[0];
   $("diagnostic-zoom").value=100;diagnosticZoom();
   $("diagnostic-message").textContent=bytes(d.bytes)+" of diagnostic crops. "+(d.warnings||[]).join(" ");
   $("diagnostic-curves").hidden=!d.curves;$("diagnostic-manifest").href=base+"manifest.json";
   if(d.curves)diagnosticPlot(d.curves);diagnosticRender();
 }catch(e){if(serial===diagnosticSerial)$("diagnostic-message").textContent=e.message;}
};
function renderResult(){
 let files=info.artifacts||[];
 let sdr=files.includes("stitched.png");
 for(let opt of $("format").options)opt.disabled=sdr&&["hdr","exr"].includes(opt.value);
 if(sdr&&["hdr","exr"].includes($("format").value))$("format").value="png";
 $("resultdesc").textContent=sdr?"16-bit SDR image. Export as PNG, TIFF or JPEG.":"Tone-mapped preview of the reconstructed HDR master.";
 let pngs=files.filter(f=>f.endsWith(".png")&&f!=="preview.png"), preferred=info.preview_file&&files.includes(info.preview_file)?info.preview_file:files.includes("preview.png")?"preview.png":pngs.at(-1);
 let key=project+":"+info.attempt+":"+preferred;
 if(key!==previewKey){previewKey=key;$("preview").hidden=!preferred;$("nopreview").hidden=!!preferred;if(preferred)$("preview").src=routeFile(preferred);}
 let list=$("downloads");list.replaceChildren();
 for(let file of files){let link=node("a",file==="panorama.hdr"?"Download HDR master":file==="stitched.png"?"Download 16-bit SDR master":file==="preview.png"?"Download 16-bit PNG preview":file.endsWith(".json")?"Download diagnostic report":"Download "+file);link.href=routeFile(file,true);list.append(link);}
}
function duration(value){
 if(value===null||value===undefined||!Number.isFinite(value))return "—";
 let n=Math.max(0,Math.floor(value)),h=Math.floor(n/3600),m=Math.floor(n%3600/60),s=n%60;
 return h?h+"h "+m+"m":m?m+"m "+s+"s":s+"s";
}
function bytes(n){
 if(!Number.isFinite(n)||n<0)return "Unavailable";
 if(n<1024)return n.toFixed(0)+" B";
 if(n<1024**2)return (n/1024).toFixed(1)+" KiB";
 if(n<1024**3)return (n/1024**2).toFixed(1)+" MiB";
 return (n/1024**3).toFixed(2)+" GiB";
}
function setMeter(id,percent){
 const el=$(id);el.hidden=!Number.isFinite(percent);
 if(!el.hidden)el.value=Math.max(0,Math.min(100,percent));
}
function renderResources(r){
 $("resources").hidden=!r;if(!r)return;
 $("ramused").textContent=bytes(r.rss_bytes);
 $("ramdetail").textContent=(r.worker_active?"Worker + server":"Server")+(Number.isFinite(r.peak_rss_bytes)?" · sampled peak "+bytes(r.peak_rss_bytes):"")+(Number.isFinite(r.ram_available_bytes)?" · "+bytes(r.ram_available_bytes)+" RAM available of "+bytes(r.ram_total_bytes):"");
 $("cpuused").textContent=Number.isFinite(r.cpu_percent)?r.cpu_percent.toFixed(1)+"%":"—";
 $("cpudetail").textContent=(r.worker_active?"Worker + server":"Server")+" · "+(r.cpu_cores||"Unknown")+" available cores"+(Number.isFinite(r.cpu_percent)?"":" · awaiting sample / restricted");
 setMeter("cpumeter",r.cpu_percent);
 $("storageused").textContent=bytes(r.project_bytes);
 $("storagedetail").textContent=bytes(r.scratch_bytes)+" temporary · sampled every 5s";
 const valid=Number.isFinite(r.disk_total_bytes)&&r.disk_total_bytes>0&&Number.isFinite(r.disk_free_bytes);
 $("diskfree").textContent=valid?bytes(r.disk_free_bytes):"—";
 $("diskused").textContent=valid?bytes(r.disk_total_bytes-r.disk_free_bytes):"Unavailable";
 $("diskdetail").textContent=valid?bytes(r.disk_free_bytes)+" free of "+bytes(r.disk_total_bytes):"Volume reading unavailable";
 setMeter("diskmeter",valid?100*(1-r.disk_free_bytes/r.disk_total_bytes):null);
}
let liveKey="",liveLoaded="",liveProject="";
function renderLivePreview(data){
 const v=data.live_preview;
 if(liveProject!==data.id){
   liveProject=data.id;liveKey="";liveLoaded="";
   $("liveimage").hidden=true;$("liveimage").removeAttribute("src");
   $("liveempty").hidden=false;$("livecompare").hidden=true;$("livecaption").hidden=true;
 }
 if(!v||!/^live-[0-9a-f]{16}\.jpg$/.test(v.file)){
   liveKey="";liveLoaded="";
   $("liveimage").hidden=true;$("liveimage").removeAttribute("src");
   $("liveempty").hidden=false;$("livecompare").hidden=true;$("livecaption").hidden=true;
   $("livetitle").textContent="";$("livedetail").textContent="";
   $("liveage").textContent="";return;
 }
 const key=data.id+":"+v.file;
 if(key!==liveKey){
   liveKey=key;
   const image=new Image();
   image.onload=()=>{
     if(liveKey!==key)return;
     image.id="liveimage";image.alt="Current processing preview";$("liveimage").replaceWith(image);
     $("liveempty").hidden=true;$("livecompare").hidden=!v.comparison;$("livecaption").hidden=false;
     $("livetitle").textContent=v.title;
     $("livedetail").textContent=[v.detail,v.width+" × "+v.height+" px source"].filter(Boolean).join(" · ");
     liveLoaded=key;
   };
   image.onerror=()=>{if(liveKey===key){liveKey="";$("liveage").textContent="Preview temporarily unavailable";}};
   image.src="api/"+data.id+"/live-preview/"+encodeURIComponent(v.file);
 }
 if(liveLoaded===key)$("liveage").textContent="Updated "+duration(Math.max(0,Date.now()/1000-v.updated_at))+" ago";
 else $("liveage").textContent="Loading snapshot…";
}
function renderPipeline(p,running,status){
 const v=p.pipeline;
 $("pipeline").hidden=!v;
 $("compactstagecount").hidden=!v||!v.current;
 if(!v)return;
 const failed=["failed","cancelled","interrupted"].includes(status);
 const stateText={complete:"Done",active:"In progress",pending:"Pending",skipped:"Skipped",reused:"Reused",failed:"Stopped"};
 function renderList(id,items){
   const list=$(id),signature=JSON.stringify([items,running,status]);
   if(list.dataset.signature===signature)return;
   list.dataset.signature=signature;
   list.replaceChildren(...items.map((item,i)=>{
     const state=item.state==="active"&&!running?(failed?"failed":"complete"):item.state;
     const li=node("li",undefined,"pipeline-step");
     li.dataset.state=state;
     const number=node("span",state==="complete"||state==="reused"?"✓":state==="failed"?"!":String(i+1),"pipeline-number");
     number.setAttribute("aria-hidden","true");
     li.append(number,node("span",item.label,"pipeline-label"),node("span",stateText[state]||state,"pipeline-state"));
     if(state==="active")li.setAttribute("aria-current","step");
     return li;
   }));
 }
 const counter=v.current?"Stage "+v.current+" of "+v.total:"Preparing pipeline";
 $("compactstagecount").textContent=counter;
 const stageLabel=counter+(v.attempt>1?" · Attempt "+v.attempt:"");
 if($("pipelinecount").textContent!==stageLabel)$("pipelinecount").textContent=stageLabel;
 renderList("pipelinestages",v.stages||[]);
 $("angleprogress").hidden=!v.angle;
 if(v.angle){
   const a=v.angle;
   $("anglecounter").textContent="Angle "+a.current+" of "+a.total;
   $("framecounter").textContent=v.frame?"Frame "+v.frame.current+" of "+v.frame.total:"";
   $("anglebar").max=a.total;$("anglebar").value=a.completed;
   $("angledetail").textContent=a.completed+" of "+a.total+" angles completed"+(a.reused?" · current HDR merge recovered from checkpoint":"");
   $("stepcounter").textContent=v.current_step?"Step "+v.current_step+" of "+v.steps.length:"";
   renderList("anglesteps",v.steps||[]);
 }
}
function renderProgress(data,running){
 renderLivePreview(data);
 const p=data.progress||{};
 renderPipeline(p,running,data.status);
 if(p.performance){
   const perf=p.performance;
   $("performancehint").textContent=perf.profile+" · "+perf.threads+" OpenCV threads / "+perf.cores+" cores"+(perf.parallel_workers?" · "+perf.parallel_workers+" parallel jobs":"")+(Number.isFinite(perf.temperature_c)?" · "+perf.temperature_c+" °C at setup":"");
 }else $("performancehint").textContent="Adjusts processing threads for the next task. Image quality is unchanged.";
 const measured=Number.isFinite(p.done)&&Number.isFinite(p.total)&&p.total>0;
 const overall=$("renderprogress"),stage=$("stageprogress");
 $("taskspinner").hidden=!running;
 $("overallpercent").textContent=Number.isFinite(p.overall)?p.overall.toFixed(1)+"%":"Starting…";
 if(Number.isFinite(p.overall))overall.value=p.overall;else overall.removeAttribute("value");
 $("elapsed").textContent=duration(p.elapsed_seconds);
 $("stageelapsed").textContent=duration(Number.isFinite(p.stage_elapsed_seconds)?p.stage_elapsed_seconds+(running?(p.update_age_seconds||0):0):null);
 $("stageeta").textContent=running&&p.stage_eta_seconds!=null?"~"+duration(p.stage_eta_seconds):"—";
 $("compacteta").textContent=$("stageeta").textContent;
 $("compacttask").textContent=running?({analyzing:"Analyzing",rendering:"Rendering",exporting:"Exporting"}[data.status]||"Processing"):({failed:"Failed",cancelled:"Cancelled",interrupted:"Interrupted"}[data.status]||"Task ended");
 const operation=[...(p.path||[]),p.stage||"Starting worker"].join(" / ");
 $("compactstage").textContent=operation;
 $("compactstage").title=operation;
 $("stagepath").textContent=(p.path||[]).join(" / ");
 $("stage").textContent=p.stage||"Starting worker";
 $("stagedetail").textContent=p.detail||"";
 $("stageunits").textContent=measured?p.done.toLocaleString()+" / "+p.total.toLocaleString()+" completed":"Waiting for measurable progress";
 $("stagepercent").textContent=measured?Math.round(100*p.done/p.total)+"%":"";
 if(measured)stage.value=100*p.done/p.total;else stage.removeAttribute("value");
 $("activity").textContent=!running?"Task "+data.status+".":p.cancel_requested?"Cancellation requested…":p.update_age_seconds>20?"Engine is still in this operation. Last report "+duration(p.update_age_seconds)+" ago; native calls may not expose intermediate progress.":p.updated_at?"Last engine update "+duration(p.update_age_seconds)+" ago.":"Waiting for first engine report…";
 $("stagehistory").replaceChildren(...(p.history||[]).map(entry=>node("li",entry)));
 const log=$("log"),follow=log.scrollHeight-log.scrollTop-log.clientHeight<40;
 log.textContent=data.log||"Starting…";if(follow)log.scrollTop=log.scrollHeight;
}
const manualLabels={register:"Register exposure frames",calibrate:"Calibrate camera response",merge:"Merge HDR angles",geometry:"Solve panorama geometry",blend:"Blend and crop panorama",master:"Write HDR master",preview:"Generate PNG preview and report"};
function renderManual(data){
 const m=data.manual_pipeline,running=active.has(data.status);
 $("manual-controls").hidden=!m;
 if(!m)return;
 $("manual-summary").textContent=m.completed.length+" of 7 stages saved · "+(m.running?"Running "+manualLabels[m.running]:m.next?"Ready: "+manualLabels[m.next]:"All stages completed");
 const signature=JSON.stringify([data.id,data.attempt,m,running,data.status]);
 const root=$("manual-stages");
 if(root.dataset.signature===signature)return;
 root.dataset.signature=signature;
 root.replaceChildren(...Object.entries(manualLabels).map(([id,label],i)=>{
   const done=m.completed.includes(id),ready=m.next===id&&!running;
   const li=node("li",undefined,"manual-stage");
   li.append(node("span",(i+1)+". "+label));
   const controls=node("div",undefined,"manual-stage-actions");
   let response=null;
   if(id==="merge"){
     response=document.createElement("select");
     response.setAttribute("aria-label","Camera response method");
     response.append(new Option("Calibrated response","calibrated"),new Option("Standard inverse sRGB","srgb"));
     response.value=m.response_method||"calibrated";
     response.disabled=running||(!ready&&!done);
     controls.append(response);
   }
   const b=node("button",done?(running?"Saved":"Rerun"):m.running===id?"Running…":ready?(["failed","cancelled","interrupted"].includes(data.status)?"Retry":"Run"):"Waiting","secondary");
   b.disabled=running||(!ready&&!done);
   b.setAttribute("aria-label",(done?"Rerun ":"Run ")+label);
   b.onclick=()=>{
     if(done&&!confirm("Rerun "+label+"? This deletes this stage and all later generated outputs, including affected results, exports and diagnostic crops. Download anything you want to keep first. Earlier stages and original photos are retained."))return;
     const payload={stage:id,attempt:data.attempt,confirmed:done};
     if(response)payload.response_method=response.value;
     action(done?"manual-rerun":"manual-next",payload);
   };
   if(done)li.firstChild.textContent+=" · Saved";
   controls.append(b);li.append(controls);return li;
 }));
}
function renderInfo(data,initial=false){
 let prior=info?.status;info=data;
 $("diagnostic-actions").hidden=!data.diagnostics_available;
 renderManual(data);
 $("storageactions").hidden=false;$("manage-storage").disabled=active.has(data.status)||uploading;
 // Keep the selected project's menu label in sync with the live status.
 const option=Array.from($("projects").options).find(o=>o.value===data.id);
 if(option&&data.name)option.textContent=data.name+" · "+data.status;
 $("performance").disabled=active.has(data.status)||uploading;if(!active.has(data.status))$("performancehint").textContent="Adjusts processing threads for the next task. Image quality is unchanged.";document.body.dataset.running=String(active.has(data.status));renderResources(data.resources);$("status").textContent=data.status;$("count").textContent=data.count+" imported photos";
 $("files").disabled=data.status!=="import"||uploading;document.querySelector(".drop").classList.toggle("unavailable",$("files").disabled);$("analyze").disabled=data.count===0||uploading||active.has(data.status);
 importTypeUI(data);
 if(data.import_mode==="mixed"){$("files").disabled=true;$("analyze").disabled=true;document.querySelector(".drop").classList.add("unavailable");}
 syncGroups(data);
 workflowUI();
 if(active.has(data.status)){
   show("task");$("tasktitle").textContent={analyzing:"Analyzing photos",rendering:"Combining photos",exporting:"Creating export"}[data.status];
   $("taskdesc").textContent=data.manual_pipeline?.running?"Only this stage is running. Overall progress refers to this stage.":"Keep Termux running. Completed JPEG angle merges can be reused.";
   renderProgress(data,true);
   $("cancel").hidden=false;$("cancel").disabled=!!data.progress?.cancel_requested;$("retry").hidden=true;return;
 }
 if(data.status==="staged"&&(initial||prior!==data.status)){
   show("task");$("tasktitle").textContent="Stage completed";$("taskdesc").textContent="Inspect the saved output and select the next stage when ready.";renderProgress(data,false);$("cancel").hidden=true;$("retry").hidden=false;return;
 }
 if(["failed","cancelled","interrupted"].includes(data.status)&&(initial||prior!==data.status)){
   show("task");$("tasktitle").textContent=data.status==="failed"?"Processing failed":"Task "+data.status;$("taskdesc").textContent="Inspect the log, then return to the workflow. Existing originals are safe.";renderProgress(data,false);$("cancel").hidden=true;$("retry").hidden=false;return;
 }
 if(initial||prior!==data.status){
   if(data.status==="review")show("review");
   else if(data.status==="result"){show("result");renderResult();}
   else if(data.status==="import")show("import");
 }else if(screen==="result")renderResult();
 if(screen==="import")show("import");
}
async function refresh(){
 if(polling||uploading||changing||!project)return;polling=true;let id=project,epoch=requestEpoch;
 try{let data=await api(id);if(id===project&&epoch===requestEpoch&&!changing)renderInfo(data);}catch(e){error(e);}finally{polling=false;}
}
async function action(name,payload){
 if(!project||changing)return;changing=true;requestEpoch++;clearError();
 try{let data=await api(project+"/"+name,payload);if(data.id)renderInfo(data);return data;}catch(e){error(e);$("error").focus();return null;}finally{changing=false;}
}
function currentGroups(){return Array.from({length:groupCount},(_,g)=>assignments.map((v,i)=>v===g?i:-1).filter(i=>i>=0)).filter(g=>g.length);}
async function saveGroups(){
 if(info.settings.mode==="raw")return true;
 let groups=currentGroups();
 return !!await action("review",{groups});
}
$("manage-storage").onclick=()=>{if(!project||!info||uploading||changing||active.has(info.status))return;$("storage-dialog").showModal();};
$("cleanup-close").onclick=()=>$("storage-dialog").close();
async function cleanupProject(mode){
 if(!project||!info||uploading||changing||active.has(info.status))return;
 const message=mode==="restart"?"Permanently delete all generated results, exports, analysis and caches from this project? Imported photos will be kept.":"Permanently delete old renders and checkpoints? The current result and imported photos will be kept.";
 if(!confirm(message))return;
 $("storage-dialog").close();$("manage-storage").disabled=true;
 $("cleanupstatus").textContent="Cleaning storage…";
 try{
   const result=await action("cleanup",{mode,confirmed:true});
   if(!result){$("cleanupstatus").textContent="Cleanup failed. See the error above.";return;}
   if(mode==="restart"){
     revision="";assignments=[];groupCount=0;previewKey="";liveKey="";liveLoaded="";
     $("groups").replaceChildren();$("downloads").replaceChildren();
     $("preview").removeAttribute("src");$("liveimage").removeAttribute("src");
     fillSettings(result.settings);show("import");
     $("uploadstatus").textContent="Project reset. Your imported photos are ready to analyze again.";
   }
   $("cleanupstatus").textContent=(Number.isFinite(result.cleanup?.released_bytes)?bytes(result.cleanup.released_bytes)+" released. ":"Cleanup completed. ")+(mode==="restart"?"Ready to analyze again.":"Current result kept.");
 }finally{$("manage-storage").disabled=uploading||active.has(info?.status);}
}
$("cleanup-cache").onclick=()=>cleanupProject("cache");
$("cleanup-restart").onclick=()=>cleanupProject("restart");
$("new").onclick=async()=>{if(uploading||changing)return;let name=prompt("Project name","My panorama");if(name===null)return;try{let p=await api("projects",{name:name.trim()||"My panorama"});await openProject(p.id);}catch(e){error(e);}};
$("projects").onchange=()=>openProject($("projects").value).catch(error);
function importFileMode(name){
 const ext=name.toLowerCase().split(".").pop();
 if(["jpg","jpeg","png"].includes(ext))return "jpeg";
 if(["dng","cr2","cr3","nef","arw","raf","orf","rw2","pef"].includes(ext))return "raw";
 return null;
}
function importTypeUI(data){
 const locked=data?.import_mode;
 if(locked==="jpeg"||locked==="raw")$("mode").value=locked;
 $("mode").disabled=uploading||!!locked||!!(data&&data.status!=="import");
 $("importtypehint").textContent=locked==="mixed"?"This older project contains mixed formats. Create a new project and select the desired format before importing.":locked?"Photo type locked to imported "+(locked==="raw"?"RAW":"JPEG / PNG")+" files. Select mixed files; only matching photos are copied.":"Select photos of any type together. Only files matching your selected photo type will be imported.";
}
$("files").onchange=async()=>{
 if(!project){error(Error("Create a project first using New project."));return;}
 if(uploading||changing||info.status!=="import")return;
 const selected=Array.from($("files").files),mode=$("mode").value;
 if(!selected.length)return;
 clearError();
 const files=selected.filter(f=>importFileMode(f.name)===mode);
 const skipped=selected.length-files.length;
 const wrongType=selected.filter(f=>importFileMode(f.name)&&importFileMode(f.name)!==mode).length;
 const unsupported=skipped-wrongType;
 const summary=skipped?" Skipped "+skipped+" ("+wrongType+" other photo type, "+unsupported+" unsupported).":"";
 if(!files.length){
   $("uploadstatus").textContent="No matching "+(mode==="raw"?"RAW":"JPEG / PNG")+" photos selected."+summary;
   $("files").value="";return;
 }
 uploading=true;requestEpoch++;
 $("files").disabled=true;$("mode").disabled=true;$("analyze").disabled=true;$("new").disabled=true;$("projects").disabled=true;$("manage-storage").disabled=true;
 let progress=$("uploadprogress");progress.hidden=false;progress.max=files.length;progress.value=0;
 let done=0;
 try{
   for(let i=0;i<files.length;i++){
     const file=files[i];$("uploadstatus").textContent="Importing "+(i+1)+" of "+files.length+": "+file.name+summary;
     const r=await fetch("api/"+project+"/upload",{method:"POST",headers:{"X-Filename":encodeURIComponent(file.name),"X-Photo-Type":mode,"Content-Type":"application/octet-stream"},body:file});
     const v=await r.json();if(!r.ok)throw Error(v.error);
     done++;progress.value=done;info.count=v.count;info.import_mode=v.import_mode;info.settings.mode=mode;
     $("count").textContent=v.count+" imported photos";
   }
   $("uploadstatus").textContent="Imported "+done+" of "+selected.length+" selected files."+summary+" Ready to analyze.";
 }catch(e){error(e);$("uploadstatus").textContent="Imported "+done+" of "+files.length+" matching files before an error."+summary;}
 finally{
   uploading=false;$("files").value="";$("files").disabled=false;$("new").disabled=false;$("projects").disabled=false;$("manage-storage").disabled=false;progress.hidden=true;
   importTypeUI(info);workflowUI();$("analyze").disabled=!info.count||info.import_mode==="mixed";await refresh();
 }
};
$("analyze").onclick=()=>action("analyze",settings());
$("addgroup").onclick=()=>{groupCount++;renderGroups();};
$("savegroups").onclick=async()=>{if(await saveGroups())$("status").textContent="Groups saved";};
$("reviewnext").onclick=async()=>{if(await saveGroups())show("settings");};
async function launchRender(manual){if(!validateFocalFields())return;if(!$("mp").checkValidity()||$("mp").value===""){$("mp").reportValidity();$("mp").focus();return;}const payload=settings();payload.manual=manual;if(info.settings.mode==="jpeg"&&payload.workflow!=="photo_stitch"){payload.groups=currentGroups();payload.hashes=info.analysis.metadata.map(r=>r.sha256);}if(info.manual_pipeline?.next&&!confirm("Start a new render? The current manual attempt will no longer be the active attempt. Its files remain until storage cleanup."))return;await action("render",payload);}
$("render").onclick=()=>launchRender(false);
$("manual-start").onclick=()=>launchRender(true);
$("workflow").onchange=workflowUI;
$("projection").onchange=workflowUI;
$("stackpurpose").onchange=workflowUI;
$("mode").onchange=()=>{workflowUI();$("uploadstatus").textContent="";};
$("copylog").onclick=async()=>{try{await navigator.clipboard.writeText($("log").textContent);$("copylog").textContent="Copied";setTimeout(()=>$("copylog").textContent="Copy log",1500);}catch(e){error(e);}};
$("logbottom").onclick=()=>{$("log").scrollTop=$("log").scrollHeight;};
$("cancel").onclick=async()=>{let r=await action("cancel",{});if(r)$("cancel").disabled=true;};
$("retry").onclick=()=>{let target=info.last_task==="analyze"?"import":info.last_task==="export"&&allowed("result")?"result":"settings";show(target);if(target==="result")renderResult();};
$("rerender").onclick=()=>show("settings");
$("zoom").oninput=()=>{$("preview").style.width=$("zoom").value+"%";$("zoomvalue").textContent=$("zoom").value+"%";};
$("ev").oninput=()=>{$("evvalue").textContent=$("ev").value+" EV";};
$("export").onclick=()=>action("export",{format:$("format").value,ev:Number($("ev").value)});
$("previewexport").onclick=()=>action("export",{format:"png",ev:Number($("ev").value),preview:true});
for(let b of document.querySelectorAll("#steps button"))b.onclick=()=>{if(allowed(b.dataset.step)){show(b.dataset.step);if(b.dataset.step==="result")renderResult();}};
(async()=>{try{await projects();let id=$("projects").options[1]?.value;if(id)await openProject(id);else {$("files").disabled=true;document.querySelector(".drop").classList.add("unavailable");$("analyze").disabled=true;show("import");$("uploadstatus").textContent="Create a project to begin.";} }catch(e){error(e);}})();
setInterval(refresh,1700);
