'use strict';
const $=id=>document.getElementById(id), Core=RemoteClientCore, t=(...args)=>VelaI18n.t(...args);
let authentication=null, token=null, peer=null, control=null, pointer=null, mediaID=null;
let rememberedBrowser=false,submitText=Core.textSender();
let candidates=[],candidateOffset=0,polling=null,statsTimer=null,retryTimer=null;
let retryKind=null,lastSessionState=null,channelTimer=null;
let sequence=0,connected=false,inputAllowed=false,connecting=false,connectionEpoch=0;
let lastMove=null,moveFrame=null,retryCount=0,deliberateClose=false,viewOnly=false;
let displays=[],captureInfo={},previousStats=null,noticeTimer=null,activePanel=null,dragging=false;
let mousePanelChoice='auto',mouseLayoutFrame=null;
let keyboardLayout='side';
const keyboardLayoutKey='vela.keyboardLayout';
try{const saved=localStorage.getItem(keyboardLayoutKey);if(['side','bottom'].includes(saved))keyboardLayout=saved;}catch{}
const touchModeKey='vela.touchMode';
try{const saved=localStorage.getItem(touchModeKey);if(['trackpad','direct'].includes(saved))$('touch-mode').value=saved;}catch{}
let streamInfo=null,videoCodec='H264',streamDiagnostics={},feedbackBusy=false,losslessChannel=null,frameSyncSupported=false,frameCallback=null,identityWorker=null,encodedMetadataSupported=false,disableEncodedTransform=false;
let forceH264=false,hevcAttempted=false,hevcVerifiedLocally=false,lastVideoProgress=0,lastDecodedFrames=-1;
let hasControlled=false;
let gestureZoom=1,gestureWidth=0,touchFrame=null;
const losslessPreferenceKey='vela.losslessTextEnhancement';
try{const saved=localStorage.getItem(losslessPreferenceKey);if(saved==='on'||saved==='off')$('lossless-text').checked=saved==='on';}catch{}
const losslessCanvas=$('lossless-canvas'),losslessContext=losslessCanvas.getContext('2d');
const losslessReceiver=new DesktopLosslessReceiver({
  decode:png=>createImageBitmap(new Blob([png],{type:'image/png'})),
  clear:()=>{losslessCanvas.hidden=true;losslessContext.clearRect(0,0,losslessCanvas.width,losslessCanvas.height);},
  draw:(image,x,y,width,height)=>{
    if(!$('lossless-text').checked||sessionInfo?.recovering||sessionInfo?.state==='locked'||sessionInfo?.requiresAccountVerification)return;
    if(losslessCanvas.width!==width||losslessCanvas.height!==height){losslessCanvas.width=width;losslessCanvas.height=height;}
    losslessContext.drawImage(image,x,y);losslessCanvas.hidden=false;
  }
});
let lastLosslessStatusKey=null,cachedH264Profiles=null;
function observeVideoFrame(epoch){
  if(epoch!==connectionEpoch||!$('video').requestVideoFrameCallback)return;
  frameCallback=$('video').requestVideoFrameCallback((_,metadata)=>{
    if(epoch!==connectionEpoch)return;
    frameSyncSupported=Number.isInteger(metadata.rtpTimestamp);
    const available=frameSyncSupported&&encodedMetadataSupported;
    const statusKey=`${available}:${VelaI18n.language}`;
    if(statusKey!==lastLosslessStatusKey){
      lastLosslessStatusKey=statusKey;
      $('lossless-text').disabled=!available;
      $('lossless-status').textContent=available?t("Frame synchronization available"):t("Lossless enhancement unavailable in this browser");
    }
    if(frameSyncSupported)losslessReceiver.present(metadata.rtpTimestamp,metadata.width,metadata.height);else losslessReceiver.reset();
    observeVideoFrame(epoch);
  });
}
$('lossless-text').addEventListener('change',()=>{
  try{localStorage.setItem(losslessPreferenceKey,$('lossless-text').checked?'on':'off');}catch{}
  losslessReceiver.reset();identityWorker?.postMessage({type:'enabled',enabled:$('lossless-text').checked});
  if(hevcAttempted||(!$('lossless-text').checked&&hevcVerifiedLocally&&!forceH264)){startPeer();return;}
  sendStreamFeedback(connectionEpoch);
});
const streamPreferenceKey='vela.streamPreference';
try{const saved=localStorage.getItem(streamPreferenceKey);if(['automatic','text','motion'].includes(saved))$('stream-preference').value=saved;}catch{}
function streamFeedback(extra={}){
  return {lossless:$('lossless-text').checked&&frameSyncSupported&&encodedMetadataSupported,preference:$('stream-preference').value,...Core.viewportFeedback($('screen').clientWidth,$('screen').clientHeight,window.devicePixelRatio,$('zoom').value),...extra};
}
async function sendStreamFeedback(epoch,extra={}){
  if(feedbackBusy||!mediaID||epoch!==connectionEpoch)return;
  feedbackBusy=true;
  try{await api('stream-feedback',{mediaID,feedback:streamFeedback(extra)});}catch{}finally{if(epoch===connectionEpoch)feedbackBusy=false;}
}
$('stream-preference').addEventListener('change',()=>{try{localStorage.setItem(streamPreferenceKey,$('stream-preference').value);}catch{}sendStreamFeedback(connectionEpoch);});
let virtualSupported=false,virtualBusy=false;
let blackoutSupported=false,privacyBusy=false,sessionInfo=null;
let displayChanging=false,displayRevision=0,previewTimer=null,previewGeneration=0,previewInFlight=false,nextPreview=0;
const displayCards=new Map(),previewCanvas=document.createElement('canvas');
let lastPoint={x:.5,y:.5},touches=new Map(),touchGesture=null,longPressTimer=null;
const heldKeys=new Set(),heldModifiers=new Set(),mouseButtons=new Set();
const modifierName=Core.modifierName;
function message(text='',persistent=false){
  clearTimeout(noticeTimer);$('message').textContent=t(text);$('message').hidden=!text;
  if(text&&!persistent)noticeTimer=setTimeout(()=>{$('message').hidden=true;},8000);
}
function state(text,live=false){$('connection').textContent=text;$('connection').classList.toggle('live',live);updateControlState();}
function channelsReady(){return control?.readyState==='open'&&pointer?.readyState==='open';}
function canInput(){return connected&&inputAllowed&&!viewOnly&&!displayChanging&&!virtualBusy&&activePanel!=='display-panel'&&channelsReady();}
function updateControlState(){
  const ready=canInput();
  const lockStatus=sessionInfo?.automaticPrivacy?t("Private lock screen · Password entry available"):t("System locked · Password entry available");
  let state;
  if(!connected)state=t("Connecting…");
  else if(sessionInfo?.requiresAccountVerification)state=t("Current user session unavailable");
  else if(sessionInfo?.recovering)state=t("Restoring video…");
  else if(!channelsReady())state=t("Connecting control channel…");
  else if(!inputAllowed)state=t("View only · Access not granted");
  else if(viewOnly)state=t("View only");
  else if(displayChanging)state=t("Switching display…");
  else if(activePanel==='display-panel')state=t("Input paused · Display overview");
  else if(dragging)state=t("Dragging · Click to release");
  else if(sessionInfo?.state==='locked')state=lockStatus;
  else if(sessionInfo?.state==='blackout')state=t("Virtual display only · Control ready");
  else state=t("Control ready · Keyboard and mouse available");
  $('control-state').textContent=state;
  $('control-state').title=state;
  document.querySelectorAll('[data-remote-input]').forEach(button=>button.disabled=!ready);
  $('input-hint').hidden=hasControlled||!ready||!!activePanel;
  const locked=sessionInfo?.state==='locked';
  $('text').hidden=locked;$('lock-text').hidden=!locked;
  $('text-submit').textContent=locked?t("Send to password field ↗"):t("Send text ↗");
  $('lock-text-note').hidden=!locked;
  updateVirtualControls();
  updatePrivacyControls();
  syncDisplayPreviews();
  $('trackpad-area').setAttribute('aria-disabled',String(!ready));
}
function updateVirtualControls(){
  const current=displays.find(display=>display.isVirtual);
  const manageable=virtualSupported&&sessionInfo?.canManageVirtualDisplay!==false;
  $('create-virtual').disabled=!manageable||virtualBusy||privacyBusy||displayChanging||!connected||!mediaID||viewOnly;
  $('create-virtual').textContent=virtualBusy?t("Updating…"):current?t("Update and switch"):t("Create and switch");
  $('virtual-options-toggle').textContent=current?t("Edit virtual display"):t("Add virtual display");
  $('virtual-options-toggle').disabled=$('create-virtual').disabled;
  $('remove-virtual').hidden=!current||sessionInfo?.automaticPrivacy===true;$('remove-virtual').disabled=$('create-virtual').disabled;
  for(const id of ['virtual-preset','virtual-width','virtual-height','virtual-hidpi'])$(id).disabled=virtualBusy||!virtualSupported;
}
function updatePrivacyControls(){
  const isOff=sessionInfo?.displaySleepRequested||sessionInfo?.state==='blackout',local=sessionInfo?.state==='local';
  const automatic=sessionInfo?.automaticPrivacy===true;
  const companion=sessionInfo?.companionBlackout===true;
  for(const id of ['manual-privacy-help','privacy-form','manual-privacy-recovery','manual-privacy-lock'])$(id).hidden=automatic||companion;
  $('automatic-privacy-help').hidden=!automatic;
  $('begin-privacy').disabled=!blackoutSupported||!connected||!mediaID||privacyBusy||virtualBusy||viewOnly||!local||!sessionInfo?.canEnterPrivacy||sessionInfo?.localWakePermission===false||sessionInfo?.recovering;
  $('begin-privacy').textContent=privacyBusy?t("Turning off physical displays…"):isOff?t("Physical displays are off"):t("Turn off physical displays, keep virtual display");
  $('restore-physical').hidden=!isOff||companion;$('restore-physical').disabled=privacyBusy||!connected||viewOnly;
  $('restore-physical').textContent=automatic?t("Lock Mac and restore physical displays"):t("Restore all physical displays");
  $('show-physical').hidden=!automatic||!isOff||sessionInfo?.state!=='blackout';
  $('show-physical').disabled=$('restore-physical').disabled||sessionInfo?.recovering;
  const displayLocked=isOff&&(!companion||sessionInfo?.recovering);
  $('display').disabled=displayLocked||virtualBusy||displayChanging;$('quality').disabled=displayLocked||virtualBusy||displayChanging;
  const labels={local:t("Local session · Physical displays can show the desktop"),locked:t("System locked · Unlock in the on-screen password field"),detached:t("Return to this user session on the host Mac"),blackout:t("Physical displays are off · Local input restores them"),unavailable:t("Current user session unavailable")};
  let hint=labels[sessionInfo?.state]||t("Reading display status…");
  if(companion&&sessionInfo?.state==='blackout')hint=t("Use the host Mac’s keyboard, mouse, or trackpad to restore physical displays.");
  if(automatic&&isOff&&sessionInfo?.state==='locked')hint=t("Private display only · Unlock in the macOS password field");
  if(local&&!sessionInfo?.canEnterPrivacy)hint+=t(" · Create and select a virtual display first");
  if(local&&sessionInfo?.localWakePermission===false)hint+=t(" · Grant Vela Input Monitoring access on the host Mac");
  $('privacy-status').textContent=blackoutSupported?hint:t("This system does not support disabling physical displays.");
}
function renderSessionOverlay(){
  if(!connected)return;
  const blocked=!!sessionInfo?.requiresAccountVerification||sessionInfo?.state==='unavailable';
  const recovering=!!sessionInfo?.recovering;
  $('screen-overlay').hidden=!blocked&&!recovering;
  if(blocked){$('overlay-title').textContent=t("Current user session unavailable");$('overlay-detail').textContent=t("The connection is retained. Return to this account on the host Mac to continue.");}
  else if(recovering){$('overlay-title').textContent=sessionInfo?.state==='locked'?t("Connecting to the system lock screen"):t("Restoring session video");$('overlay-detail').textContent=sessionInfo?.state==='locked'?t("When the video is ready, click the system password field and enter the password."):t("Video and input pause briefly while displays switch.");}
}
$('privacy-form').addEventListener('submit',async event=>{
  event.preventDefault();if(privacyBusy||!connected||!mediaID||viewOnly)return;
  release();privacyBusy=true;updateControlState();
  const epoch=connectionEpoch;
  try{
    await api('session/blackout',{mediaID,videoReady:$('video').videoWidth>0&&$('video').currentTime>0});
    if(epoch===connectionEpoch){message(t("Physical displays are off. Remote control continues on the virtual display. Local input restores physical displays."));closePanels();}
  }catch(error){if(epoch===connectionEpoch)message(error.message);}
  finally{if(epoch===connectionEpoch){privacyBusy=false;updateControlState();}}
});
async function restorePhysical(showDesktop){
  if(privacyBusy||!mediaID)return;
  if(showDesktop&&!window.confirm(t("Anyone near the host Mac can see the current desktop after you restore physical displays.")))return;
  release();privacyBusy=true;updateControlState();
  const epoch=connectionEpoch;
  try{await api('session/restore-displays',{mediaID,showDesktop});if(epoch===connectionEpoch)message(t("Physical displays restored. Remote control can continue."));}
  catch(error){if(epoch===connectionEpoch)message(error.message);}
  finally{if(epoch===connectionEpoch){privacyBusy=false;updateControlState();}}
}
$('restore-physical').addEventListener('click',()=>restorePhysical(false));
$('show-physical').addEventListener('click',()=>restorePhysical(true));
function updateVirtualSummary(){
  const width=Number($('virtual-width').value),height=Number($('virtual-height').value),scale=$('virtual-hidpi').checked?2:1;
  $('virtual-summary').textContent=t("Desktop {0} × {1}, output {2} × {3} pixels.", width/scale, height/scale, width, height);
}
function displayName(display){
  if(display.name==='Main Display'||display.name==='Vela Virtual Display')return t(display.name);
  return display.name==='Display '+display.id?t('Display {0}',display.id):display.name;
}
function setDisplays(value,selected){
  $('display').setAttribute('data-no-i18n','');
  displays=value;$('display').replaceChildren(...displays.map(display=>new Option(`${displayName(display)} · ${display.width}×${display.height}`,String(display.id))));
  if(selected!==undefined&&displays.some(display=>String(display.id)===String(selected)))$('display').value=String(selected);
  if(activePanel==='display-panel')renderDisplayCards();
  updateVirtualControls();renderQuality();
}
function setVirtualSettingsOpen(open){
  $('virtual-controls').hidden=!open;
  $('virtual-options-toggle').setAttribute('aria-expanded',String(open));
  if(open)$('virtual-controls').scrollIntoView({block:'nearest'});
}
$('virtual-options-toggle').addEventListener('click',()=>setVirtualSettingsOpen($('virtual-controls').hidden));
function renderDisplayCards(){
  displayCards.clear();nextPreview=0;
  const cards=displays.map(display=>{
    const button=document.createElement('button'),thumbnail=document.createElement('span');
    const image=document.createElement('img'),placeholder=document.createElement('span');
    const name=document.createElement('span'),detail=document.createElement('span');
    button.className='display-card';button.type='button';button.dataset.displayId=String(display.id);
    thumbnail.className='display-thumbnail';image.alt='';image.hidden=true;
    placeholder.textContent=t("Preview unavailable");thumbnail.append(placeholder,image);
    name.className='display-card-name';name.setAttribute('data-no-i18n','');name.textContent=displayName(display);
    detail.className='display-card-detail';
    const size=`${display.width} × ${display.height}`;
    detail.textContent=display.isVirtual?t("Virtual display · {0}",size):t("Physical display · {0}",size);
    button.append(thumbnail,name,detail);
    button.addEventListener('click',()=>{
      if(String(display.id)===$('display').value)closePanels();
      else void changeDisplay(display.id,true);
    });
    displayCards.set(display.id,{button,image});
    return button;
  });
  $('display-grid').replaceChildren(...cards);
  updateDisplayCards();
}
function updateDisplayCards(){
  for(const [id,{button}] of displayCards){
    const selected=String(id)===$('display').value;
    button.setAttribute('aria-pressed',String(selected));
    button.disabled=displayChanging||virtualBusy||!connected||!mediaID||
      (!selected&&($('display').disabled||sessionInfo?.recovering||sessionInfo?.requiresAccountVerification));
  }
}
function clearPreview(image){image.hidden=true;image.removeAttribute('src');}
function stopDisplayPreviews(){
  if(previewTimer===null)return;
  clearInterval(previewTimer);previewTimer=null;++previewGeneration;
  previewCanvas.width=0;previewCanvas.height=0;
  for(const {image} of displayCards.values())clearPreview(image);
}
function syncDisplayPreviews(){
  updateDisplayCards();
  const visible=activePanel==='display-panel'&&!document.hidden&&connected&&mediaID&&!displayChanging&&!virtualBusy&&
    !sessionInfo?.recovering&&!sessionInfo?.requiresAccountVerification&&['local','blackout'].includes(sessionInfo?.state);
  if(!visible){stopDisplayPreviews();return;}
  if(previewTimer!==null)return;
  previewTimer=setInterval(refreshDisplayPreviews,1000);void refreshDisplayPreviews();
}
async function refreshDisplayPreviews(){
  if(document.hidden||activePanel!=='display-panel')return;
  const selectedID=Number($('display').value),selected=displayCards.get(selectedID),video=$('video');
  if(selected&&video.readyState>=2&&video.videoWidth>0&&video.videoHeight>0){
    const scale=Math.min(1,320/Math.max(video.videoWidth,video.videoHeight));
    previewCanvas.width=Math.max(1,Math.round(video.videoWidth*scale));previewCanvas.height=Math.max(1,Math.round(video.videoHeight*scale));
    try{
      previewCanvas.getContext('2d').drawImage(video,0,0,previewCanvas.width,previewCanvas.height);
      selected.image.src=previewCanvas.toDataURL('image/jpeg',0.5);selected.image.hidden=false;
    }catch{clearPreview(selected.image);}
  }
  const others=[...displayCards].filter(([id])=>id!==selectedID);
  const canPreviewOthers=()=>!sessionInfo?.recovering&&streamInfo?.state!=='limited'&&
    (sessionInfo?.state==='local'&&!sessionInfo.displaySleepRequested||sessionInfo?.state==='blackout'&&sessionInfo.companionBlackout);
  if(!canPreviewOthers()){
    for(const [,{image}] of others)clearPreview(image);
    return;
  }
  if(!others.length||previewInFlight)return;
  const [id,card]=others[nextPreview++%others.length],generation=previewGeneration;
  previewInFlight=true;
  try{
    const {jpeg}=await api('display-preview',{mediaID,displayID:id});
    if(document.hidden||generation!==previewGeneration||displayCards.get(id)!==card||!canPreviewOthers())return;
    if(typeof jpeg==='string'&&jpeg.length<=32768&&/^[A-Za-z0-9+/]+={0,2}$/.test(jpeg)){
      card.image.src=`data:image/jpeg;base64,${jpeg}`;card.image.hidden=false;
    }else clearPreview(card.image);
  }catch{if(generation===previewGeneration)clearPreview(card.image);}
  finally{previewInFlight=false;}
}
$('virtual-preset').addEventListener('change',()=>{if($('virtual-preset').value!=='custom'){const [width,height]=$('virtual-preset').value.split(',');$('virtual-width').value=width;$('virtual-height').value=height;}updateVirtualSummary();});
for(const id of ['virtual-width','virtual-height'])$(id).addEventListener('input',()=>{$('virtual-preset').value='custom';updateVirtualSummary();});
$('virtual-hidpi').addEventListener('change',updateVirtualSummary);
async function changeVirtualDisplay(remove=false){
  if(virtualBusy||!connected||!mediaID||viewOnly)return;
  const configuration={width:Number($('virtual-width').value),height:Number($('virtual-height').value),hiDPI:$('virtual-hidpi').checked};
  if(!remove){
    if(!Core.validVirtualDisplay(configuration)){message(t("Enter valid even dimensions with at most 3840×2160 total pixels. HiDPI requires at least 1280×960 landscape or 960×1280 portrait pixels."));return;}
  }
  release();virtualBusy=true;displayRevision++;losslessReceiver.reset();updateControlState();
  const epoch=connectionEpoch;
  try{
    const result=await api(remove?'virtual-display/remove':'virtual-display',{mediaID,...(!remove?{configuration}:{})});
    if(epoch!==connectionEpoch)return;
    setDisplays(result.displays,result.displayID);captureInfo={};previousStats=null;renderQuality();layoutVideo();centerView();
    setVirtualSettingsOpen(false);
    $('virtual-status').textContent=remove?t("Virtual display closed."):t("Virtual display connected. It closes when this session ends.");
    message(remove?t("Returned to another display."):t("Switched to the virtual display. Move windows into it from another Mac display."));
  }catch(error){if(epoch===connectionEpoch)message(error.message);}
  finally{if(epoch===connectionEpoch){virtualBusy=false;updateControlState();}}
}
$('create-virtual').addEventListener('click',()=>changeVirtualDisplay());$('remove-virtual').addEventListener('click',()=>changeVirtualDisplay(true));
async function api(path,body,method=body===undefined?'GET':'POST'){
  const headers={};if(token)headers.Authorization=`Bearer ${token}`;
  if(body!==undefined)headers['Content-Type']='application/json';
  let response;
  try{response=await fetch(`/api/${path}`,{method,headers,body:body===undefined?undefined:JSON.stringify(body),credentials:path==='login'||path.startsWith('device/')?'same-origin':'omit',cache:'no-store',signal:AbortSignal.timeout(20000)});}
  catch(error){throw Object.assign(new Error(error.message),{network:true});}
  let value;
  try{value=await response.json();}
  catch(error){
    if(response.ok&&(error.name==='TimeoutError'||error.name==='AbortError'||error instanceof TypeError)){
      throw Object.assign(new Error(error.message),{network:true});
    }
    throw Object.assign(new Error(t("The host returned an invalid response. Reconnect.")),{status:response.status});
  }
  if(!response.ok){const error=new Error(value.error||t("Request failed ({0})", response.status));error.status=response.status;throw error;}return value;
}
async function refreshAuthentication(){
  authentication=null;$('login-button').disabled=true;$('authentication-hint').hidden=false;
  try{
    const value=await api('authentication');if(!['customPassword','macOSAccount'].includes(value.mode)||!value.generation)throw new Error(t("Invalid host authentication method."));
    authentication=value;const system=value.mode==='macOSAccount';
    $('login-title').textContent=system?value.account:t("Your Mac");$('login-title').toggleAttribute('data-no-i18n',system);
    $('password').autocomplete=system?'off':'current-password';$('password').placeholder=system?t("Password"):t("Access password");
    $('password-label').textContent=system?t("Password for {0}", value.account):t("Vela custom password");
    $('password').value='';
  }catch(error){message(error.message,true);}finally{$('authentication-hint').hidden=true;$('login-button').disabled=!authentication;}
}
function modifiers(event={}){
  return [...new Set([...(event.shiftKey?['shift']:[]),...(event.ctrlKey?['control']:[]),...(event.altKey?['alt']:[]),...(event.metaKey?['meta']:[]),...[...heldModifiers].map(key=>modifierName[key])])];
}
function inputFailed(){
  // Finish the current gesture handler before clearing its local state.
  const epoch=connectionEpoch,current=peer;
  inputAllowed=false;
  queueMicrotask(()=>{
    if(epoch===connectionEpoch&&peer===current&&current)scheduleReconnect(t("Control channel congested. Recovering…"),'control');
  });
}
function send(input,moving=false){
  if(!canInput())return false;
  if(!Core.enqueueInput(moving?pointer:control,input)){
    if(!moving)inputFailed();
    return false;
  }
  if(!hasControlled&&!moving){hasControlled=true;$('input-hint').hidden=true;}
  return true;
}
function updateModifierButtons(){
  document.querySelectorAll('.modifier').forEach(button=>{const selected=heldModifiers.has(button.dataset.key);button.classList.toggle('selected',selected);button.setAttribute('aria-pressed',String(selected));});
}
function release({preserveTouches=false,preserveMaskedText=false,notify=true,recover=true}={}){
  if(touchFrame)cancelAnimationFrame(touchFrame);touchFrame=null;
  if(!preserveMaskedText)$('lock-text').value='';
  const sent=notify&&Core.enqueueInput(control,{type:'release'});
  if(notify&&recover&&connected&&!sent&&control?.readyState!=='connecting')inputFailed();
  heldKeys.clear();heldModifiers.clear();mouseButtons.clear();dragging=false;lastMove=null;
  clearTimeout(longPressTimer);if(!preserveTouches){touches.clear();touchGesture=null;}
  if(moveFrame)cancelAnimationFrame(moveFrame);moveFrame=null;
  $('drag-toggle').setAttribute('aria-pressed','false');updateModifierButtons();updateControlState();scheduleMouseLayout();
  return sent;
}
function stopChannelWait(){clearTimeout(channelTimer);channelTimer=null;}
function cancelRetry(){
  clearTimeout(retryTimer);retryTimer=null;retryKind=null;
}
function closePeer(){
  // Invalidate all asynchronous work, including callbacks already queued by a worker.
  ++connectionEpoch;connecting=false;cancelRetry();stopChannelWait();
  release({recover:false});connected=false;inputAllowed=false;clearInterval(polling);polling=null;clearInterval(statsTimer);statsTimer=null;
  feedbackBusy=false;displayChanging=false;virtualBusy=false;privacyBusy=false;
  for(const channel of [control,pointer,losslessChannel]){
    if(channel)channel.onopen=channel.onclose=channel.onerror=channel.onmessage=null;
  }
  if(peer){peer.onconnectionstatechange=null;peer.onicecandidate=null;peer.ontrack=null;peer.close();}
  peer=null;control=null;pointer=null;mediaID=null;candidates=[];candidateOffset=0;previousStats=null;captureInfo={};streamInfo=null;streamDiagnostics={};videoCodec='H264';
  sessionInfo=null;losslessReceiver.reset();frameSyncSupported=false;lastLosslessStatusKey=null;losslessChannel=null;identityWorker?.terminate();identityWorker=null;encodedMetadataSupported=false;
  if(frameCallback!==null&&$('video').cancelVideoFrameCallback)$('video').cancelVideoFrameCallback(frameCallback);frameCallback=null;
  $('video').srcObject=null;$('screen-overlay').hidden=false;updateControlState();
}
function layoutVideo(anchor=null){
  const screen=$('screen'),old=$('surface').getBoundingClientRect(),view=screen.getBoundingClientRect();
  const center=Core.point(old,view.left+screen.clientWidth/2,view.top+screen.clientHeight/2,true)||{x:.5,y:.5};
  const size=Core.surfaceSize($('video').videoWidth,$('video').videoHeight,$('screen').offsetWidth,$('screen').offsetHeight,$('zoom').value==='gesture'?'fit':$('zoom').value,window.devicePixelRatio);
  if($('zoom').value==='gesture'&&gestureWidth>0){const aspect=size.height/size.width;size.width=gestureWidth;size.height=gestureWidth*aspect;}
  $('surface').style.width=`${size.width}px`;$('surface').style.height=`${size.height}px`;
  $('surface').style.marginTop=`${Math.max(0,(screen.offsetHeight-size.height)/2)}px`;
  updateQuickZoom(size.width);
  const updated=$('surface').getBoundingClientRect();
  screen.scrollLeft+=updated.left+(anchor?.source?.x??center.x)*size.width-(anchor?.client?.x??view.left+screen.clientWidth/2);
  screen.scrollTop+=updated.top+(anchor?.source?.y??center.y)*size.height-(anchor?.client?.y??view.top+screen.clientHeight/2);
}
new ResizeObserver(layoutVideo).observe($('screen'));
new ResizeObserver(()=>{if(activePanel==='keyboard-panel')$('desktop').style.setProperty('--keyboard-space',`${$('keyboard-panel').offsetHeight+20}px`);}).observe($('keyboard-panel'));
new ResizeObserver(()=>{
  if(activePanel==='mouse-panel')$('desktop').style.setProperty('--trackpad-space',`${$('mouse-panel').offsetHeight}px`);
}).observe($('mouse-panel'));
$('video').addEventListener('resize',()=>{losslessReceiver.reset();layoutVideo();scheduleMouseLayout();});$('video').addEventListener('loadedmetadata',()=>{layoutVideo();scheduleMouseLayout();});
$('zoom').addEventListener('change',()=>{release();layoutVideo();sendStreamFeedback(connectionEpoch);});
// Fit uses the viewport without scrollbars. Scrollbars would otherwise change the scale between zoom steps.
const maxFitZoom=8;
function fitWidth(){
  return Core.surfaceSize($('video').videoWidth,$('video').videoHeight,$('screen').offsetWidth,$('screen').offsetHeight,'fit').width;
}
function updateQuickZoom(width){
  const fit=fitWidth(),available=!!$('video').videoWidth&&fit>0;
  const ratio=available?width/fit:1;
  if(available&&$('zoom').value==='gesture'){
    $('zoom').selectedOptions[0].textContent=t("{0}× · Relative to fit",ratio.toFixed(1));
  }
  $('zoom-out').disabled=!available||ratio<=1.001;
  $('zoom-in').disabled=!available||ratio>=maxFitZoom-.001;
  $('zoom-fit').disabled=!available;
  $('zoom-fit').textContent=$('zoom').value==='fit'?t("Fit"):Number(ratio.toFixed(1))+'×';
}
function quickZoom(direction){
  const fit=fitWidth();
  if(!fit||!$('video').videoWidth)return;
  const ratio=$('surface').getBoundingClientRect().width/fit;
  const next=direction===0?1:Math.max(1,Math.min(maxFitZoom,ratio*1.5**direction));
  release();
  setGestureZoom(next);
  sendStreamFeedback(connectionEpoch);
}
$('zoom-in').addEventListener('click',()=>quickZoom(1));
$('zoom-out').addEventListener('click',()=>quickZoom(-1));
$('zoom-fit').addEventListener('click',()=>quickZoom(0));
function setGestureZoom(value,anchor){
  gestureWidth=fitWidth()*value;
  gestureZoom=value;
  if(Math.abs(value-1)<=.001){
    $('zoom').value='fit';
    $('zoom').querySelector('option[value="gesture"]')?.remove();
    layoutVideo(anchor);
    return;
  }
  let option=$('zoom').querySelector('option[value="gesture"]');
  if(!option){option=document.createElement('option');option.value='gesture';$('zoom').append(option);}
  $('zoom').value='gesture';
  layoutVideo(anchor);
}
function centerView(){$('screen').scrollLeft=($('screen').scrollWidth-$('screen').clientWidth)/2;$('screen').scrollTop=($('screen').scrollHeight-$('screen').clientHeight)/2;}
$('center-view').addEventListener('click',centerView);
function mousePanelCanDock(){
  const workspace=$('workspace'),video=$('video');
  if(!matchMedia('(orientation: landscape)').matches||workspace.clientHeight<300||!video.videoWidth||!video.videoHeight)return false;
  const reserved=parseFloat(getComputedStyle(workspace).getPropertyValue('--mouse-sidebar-space'));
  const fittedWidth=Math.min(workspace.clientWidth,workspace.clientHeight*video.videoWidth/video.videoHeight);
  return workspace.clientWidth-reserved>=Math.max(320,fittedWidth);
}
function scheduleMouseLayout(){
  if(mouseLayoutFrame!==null)return;
  mouseLayoutFrame=requestAnimationFrame(()=>{mouseLayoutFrame=null;updateMouseLayout();updateKeyboardLayout();});
}
function updateKeyboardLayout(){
  const workspace=$('workspace'),width=Math.round(Math.min(680,Math.max(440,workspace.clientWidth*.52)));
  const available=matchMedia('(orientation: landscape)').matches&&workspace.clientHeight>=180&&workspace.clientWidth-width-12>=320;
  workspace.style.setProperty('--keyboard-sidebar-width',`${width}px`);
  workspace.style.setProperty('--keyboard-sidebar-space',`${width+12}px`);
  $('keyboard-layout-switch').hidden=!available;
  document.querySelectorAll('[data-keyboard-layout]').forEach(button=>button.setAttribute('aria-pressed',String(button.dataset.keyboardLayout===keyboardLayout)));
  $('desktop').classList.toggle('keyboard-docked',activePanel==='keyboard-panel'&&available&&keyboardLayout==='side');
}
document.querySelectorAll('[data-keyboard-layout]').forEach(button=>button.addEventListener('click',()=>{
  release({preserveMaskedText:true});keyboardLayout=button.dataset.keyboardLayout;
  try{localStorage.setItem(keyboardLayoutKey,keyboardLayout);}catch{}
  updateKeyboardLayout();layoutVideo();
}));
function updateMouseLayout(){
  if($('desktop').hidden||document.hidden||!token||touches.size||mouseButtons.size||dragging)return;
  const dock=mousePanelCanDock();
  if(activePanel===null&&mousePanelChoice==='auto'&&dock){
    activePanel='mouse-panel';$('mouse-panel').hidden=false;
    renderTouchControls();
    document.querySelector('[data-panel="mouse-panel"]').setAttribute('aria-expanded','true');updateControlState();
  }else if(activePanel==='mouse-panel'&&mousePanelChoice==='auto'&&!dock){
    closePanels(false);return;
  }
  $('desktop').classList.toggle('mouse-docked',activePanel==='mouse-panel'&&dock);
}
new ResizeObserver(scheduleMouseLayout).observe($('workspace'));
function closePanels(focus=true,dismissMouse=false){
  if(dismissMouse&&activePanel==='mouse-panel')mousePanelChoice='closed';
  $('lock-text').value='';
  setVirtualSettingsOpen(false);
  document.querySelectorAll('.panel').forEach(panel=>panel.hidden=true);
  document.querySelectorAll('[data-panel]').forEach(button=>button.setAttribute('aria-expanded','false'));
  activePanel=null;$('desktop').classList.remove('keyboard-open','mouse-docked','keyboard-docked','trackpad-open');updateControlState();if(focus)$('screen').focus({preventScroll:true});scheduleMouseLayout();
}
function openPanel(id){
  const closing=activePanel===id;release();closePanels(false,closing);if(closing){$('screen').focus({preventScroll:true});return;}
  if(id==='mouse-panel')mousePanelChoice='open';
  activePanel=id;$(id).hidden=false;
  renderTouchControls();
  if(id==='display-panel'){renderDisplayCards();$(id).querySelector('[data-close-panel]').focus({preventScroll:true});}
  $('desktop').classList.toggle('keyboard-open',id==='keyboard-panel');if(id==='keyboard-panel')$('desktop').style.setProperty('--keyboard-space',`${$('keyboard-panel').offsetHeight+20}px`);document.querySelectorAll(`[data-panel="${id}"]`).forEach(button=>button.setAttribute('aria-expanded','true'));updateControlState();updateMouseLayout();updateKeyboardLayout();
}
document.querySelectorAll('[data-panel]').forEach(button=>button.addEventListener('click',()=>openPanel(button.dataset.panel)));
document.querySelectorAll('[data-close-panel]').forEach(button=>button.addEventListener('click',()=>{release();closePanels(true,true);}));
function collapseToolbar(collapse){if(collapse)mousePanelChoice='closed';closePanels(true,true);$('desktop').classList.toggle('toolbar-collapsed',collapse);$('show-toolbar').hidden=!collapse;layoutVideo();}
$('collapse-toolbar').addEventListener('click',()=>collapseToolbar(true));$('show-toolbar').addEventListener('click',()=>collapseToolbar(false));
async function toggleFullscreen(){
  release();
  try{
    if(document.fullscreenElement)await document.exitFullscreen();
    else if($('desktop').classList.contains('pseudo-fullscreen'))$('desktop').classList.remove('pseudo-fullscreen');
    else if($('desktop').requestFullscreen)await $('desktop').requestFullscreen();
    else{$('desktop').classList.add('pseudo-fullscreen');message(t("System full screen is unavailable. Filling the browser page instead."));}
  }catch(error){message(t("Unable to enter full screen: {0}", t(error.message)));}
  updateFullscreen();
}
function updateFullscreen(){const full=!!document.fullscreenElement||$('desktop').classList.contains('pseudo-fullscreen');$('fullscreen').querySelector('span').textContent=full?t("Exit full screen"):t("Full screen");$('fullscreen').title=full?t("Exit full screen"):t("Enter full screen");layoutVideo();}
$('fullscreen').addEventListener('click',toggleFullscreen);document.addEventListener('fullscreenchange',()=>{release();updateFullscreen();});
async function flushCandidates(epoch){
  if(!mediaID||epoch!==connectionEpoch||!candidates.length)return;
  const pending=candidates;candidates=[];
  await Promise.all(pending.map(candidate=>epoch===connectionEpoch?api('candidate',{mediaID,candidate}):Promise.resolve()));
}
async function desktopOffer(current){
  const offer=await current.createOffer();
  const candidates=['42e0','6400','640c'].filter(prefix=>offer.sdp.includes(`profile-level-id=${prefix}`));
  if(!cachedH264Profiles){
    const checks=await Promise.all(candidates.map(async prefix=>{
      try{const result=await navigator.mediaCapabilities?.decodingInfo({type:'webrtc',video:{contentType:`video/H264;profile-level-id=${prefix}34;packetization-mode=1`,width:3840,height:2160,bitrate:48000000,framerate:30}});return result?.supported?prefix:null;}catch{return null;}
    }));
    cachedH264Profiles=checks.filter(Boolean);
  }
  const profiles=cachedH264Profiles.filter(prefix=>candidates.includes(prefix));
  const upgraded={type:'offer',sdp:Core.upgradeH264SDP(offer.sdp,profiles)};
  try{await current.setLocalDescription(upgraded);}catch{await current.setLocalDescription(offer);}
}
async function startPeer(){
  if(connecting||!token)return;
  closePeer();connecting=true;deliberateClose=false;
  const epoch=connectionEpoch;hevcAttempted=false;lastDecodedFrames=-1;lastVideoProgress=performance.now();state(t("Connecting"));$('overlay-title').textContent=t("Establishing a live connection");$('overlay-detail').textContent=t("Preparing encrypted video and control channels…");
  try{
    const selected=$('display').value,available=await api('displays');if(epoch!==connectionEpoch)return;
    if(!available.length)throw new Error(t("The host Mac has no display available for capture."));
    setDisplays(available,available.some(display=>String(display.id)===selected)?selected:available[0].id);
    if(available.length===1&&available[0].isVirtual)$('overlay-detail').textContent=t("Preparing the virtual display for remote video…");
    const canTransformFrames=!disableEncodedTransform&&typeof $('video').requestVideoFrameCallback==='function'&&typeof Worker==='function';
    const current=new RTCPeerConnection({iceServers:[],bundlePolicy:'max-bundle',encodedInsertableStreams:canTransformFrames&&typeof RTCRtpReceiver.prototype?.createEncodedStreams==='function'});peer=current;
    const transceiver=current.addTransceiver('video',{direction:'recvonly'});
    try{
      if(canTransformFrames&&(typeof RTCRtpScriptTransform==='function'||typeof transceiver.receiver?.createEncodedStreams==='function')){
        identityWorker=new Worker('/frame-identity-worker.js');const worker=identityWorker;
        worker.onmessage=event=>{if(epoch!==connectionEpoch)return;if(event.data.type==='frame'&&$('lossless-text').checked)losslessReceiver.receive(event.data).catch(()=>{});if(event.data.type==='unavailable'){encodedMetadataSupported=false;disableEncodedTransform=true;losslessReceiver.reset();scheduleReconnect(t("Lossless enhancement unavailable in this browser"),"codec");}};
        worker.onerror=()=>{if(epoch!==connectionEpoch)return;encodedMetadataSupported=false;disableEncodedTransform=true;losslessReceiver.reset();scheduleReconnect(t("Lossless enhancement unavailable in this browser"),"codec");};
        if(typeof RTCRtpScriptTransform==='function')transceiver.receiver.transform=new RTCRtpScriptTransform(worker);
        else{const streams=transceiver.receiver.createEncodedStreams();worker.postMessage({type:'streams',...streams},[streams.readable,streams.writable]);}
        worker.postMessage({type:'enabled',enabled:$('lossless-text').checked});encodedMetadataSupported=true;
      }
    }catch{identityWorker?.terminate();identityWorker=null;encodedMetadataSupported=false;}
    $('lossless-text').disabled=!encodedMetadataSupported;
    if(!encodedMetadataSupported)$('lossless-status').textContent=t("Lossless enhancement unavailable in this browser");
    const availableCodecs=RTCRtpReceiver.getCapabilities('video')?.codecs||[];
    let hevcCodecs=[];
    hevcVerifiedLocally=false;
    if(!forceH264&&availableCodecs.some(codec=>codec.mimeType.toLowerCase()==='video/h265')){
      try{
        const verification=await navigator.mediaCapabilities?.decodingInfo({type:'webrtc',video:{contentType:'video/H265;profile-id=1;tier-flag=0;level-id=156;tx-mode=SRST',width:3840,height:2160,bitrate:24000000,framerate:30}});
        if(epoch!==connectionEpoch)return;
        const verified=Core.verifiedHEVCCodecs(availableCodecs,verification);
        hevcVerifiedLocally=verified.length>0;
        if(!$('lossless-text').checked||!encodedMetadataSupported)hevcCodecs=verified;
      }catch{}
    }
    if(epoch!==connectionEpoch)return;
    hevcAttempted=hevcCodecs.length>0;
    const h264=availableCodecs.filter(codec=>codec.mimeType.toLowerCase()==='video/h264'&&codec.sdpFmtpLine?.includes('packetization-mode=1')&&/profile-level-id=(42e0|6400|640c)/i.test(codec.sdpFmtpLine));
    const codecs=[...hevcCodecs,...h264.sort((a,b)=>Number(b.sdpFmtpLine.includes('=64'))-Number(a.sdpFmtpLine.includes('=64')))];
    if(codecs.length&&transceiver.setCodecPreferences)transceiver.setCodecPreferences(codecs);
    losslessChannel=current.createDataChannel('enhancement',{ordered:false});
    losslessChannel.onmessage=event=>{if(epoch!==connectionEpoch||!$('lossless-text').checked||typeof event.data!=='string'||event.data.length>16384)return;try{losslessReceiver.receive(JSON.parse(event.data)).catch(()=>{});}catch{}};
    control=current.createDataChannel('control',{ordered:true});pointer=current.createDataChannel('pointer',{ordered:false,maxRetransmits:0});
    const ownsPeer=()=>epoch===connectionEpoch&&peer===current;
    let healthyPoll=false;
    function confirmConnected(){
      if(!connected||retryKind)return;
      if(channelsReady()){
        stopChannelWait();
        if(healthyPoll)retryCount=0;
      }else if(channelTimer===null){
        channelTimer=setTimeout(()=>{
          if(ownsPeer()&&connected&&!channelsReady())scheduleReconnect(t("Connection interrupted. Recovering…"),'control');
        },10000);
      }
    }
    for(const channel of [control,pointer]){
      channel.onopen=()=>{if(ownsPeer()){updateControlState();confirmConnected();}};
      channel.onclose=channel.onerror=()=>{
        if(ownsPeer())scheduleReconnect(t("Connection interrupted. Recovering…"),'control');
      };
    }
    current.ontrack=event=>{
      if(!ownsPeer())return;
      $('video').srcObject=new MediaStream([event.track]);
      $('video').play().catch(()=>{if(ownsPeer())message(t("Click the screen to start playback."));});
      observeVideoFrame(epoch);
    };
    current.onicecandidate=event=>{
      if(!event.candidate||!ownsPeer())return;
      candidates.push(event.candidate.toJSON());
      if(mediaID)flushCandidates(epoch).catch(error=>{if(ownsPeer())void connectionFailure(error);});
    };
    current.onconnectionstatechange=()=>{
      if(!ownsPeer())return;
      if(current.connectionState==='connected'){
        if(retryKind==='network')cancelRetry();
        if(retryKind)return;
        connected=true;confirmConnected();lastVideoProgress=performance.now();
        state(t("Connected"),true);renderSessionOverlay();message();layoutVideo();
      }else if(['failed','disconnected','closed'].includes(current.connectionState)){
        scheduleReconnect(t("Connection interrupted. Recovering…"),'network');
      }
    };
    await desktopOffer(current);if(epoch!==connectionEpoch)return;
    if(hevcAttempted&&!/^a=rtpmap:\d+ H265\/90000\r?$/im.test(current.localDescription.sdp)){hevcAttempted=false;hevcVerifiedLocally=false;}
    const answer=await api('offer',{sdp:current.localDescription.sdp,displayID:Number($('display').value),quality:$('quality').value,stream:streamFeedback(),hevc:hevcAttempted});
    if(epoch!==connectionEpoch)return;mediaID=answer.mediaID;await current.setRemoteDescription({type:'answer',sdp:answer.sdp});
    if(!ownsPeer())return;
    if(hevcAttempted&&!/^a=rtpmap:\d+ H265\/90000\r?$/im.test(answer.sdp))hevcAttempted=false;
    await flushCandidates(epoch);if(!ownsPeer())return;
    let pollBusy=false;
    const poll=async()=>{
      if(pollBusy||!ownsPeer())return;pollBusy=true;
      try{
        const revision=displayChanging||virtualBusy?null:displayRevision;
        const result=await api('poll');if(!ownsPeer()||retryKind)return;
        if(result.mediaID!==mediaID){scheduleReconnect(t(result.message||"Remote session ended"),'signaling');return;}
        if((inputAllowed&&!result.inputPermission)||lastSessionState!==result.session?.state){
          losslessReceiver.reset();release();
          if(lastSessionState!==result.session?.state||result.session?.requiresAccountVerification)$('text').value='';
        }
        inputAllowed=result.inputPermission;sessionInfo=result.session||null;lastSessionState=sessionInfo?.state;
        if(revision===displayRevision&&Array.isArray(result.displays)){
          const selected=result.displayID??$('display').value;
          if(JSON.stringify(result.displays)!==JSON.stringify(displays)||String(selected)!==$('display').value)setDisplays(result.displays,selected);
        }
        updateControlState();renderSessionOverlay();
        for(const candidate of result.candidates.slice(candidateOffset)){
          await current.addIceCandidate(candidate);if(!ownsPeer())return;
        }
        healthyPoll=true;confirmConnected();
        if(hevcAttempted&&result.videoCodec==='H264'){hevcAttempted=false;forceH264=true;}
        candidateOffset=result.candidates.length;captureInfo=result.capture||{};streamInfo=result.stream||null;streamDiagnostics=result.streamMetrics||{};videoCodec=result.videoCodec||'H264';renderQuality();
      }catch(error){if(ownsPeer())await connectionFailure(error);}finally{pollBusy=false;}
    };
    await poll();if(!ownsPeer()||!token||current.connectionState==='closed')return;
    polling=setInterval(poll,1500);statsTimer=setInterval(()=>updateStats(current,epoch).catch(()=>{}),1500);
  }catch(error){
    if(epoch!==connectionEpoch)return;
    closePeer();
    if(hevcAttempted&&!forceH264&&!error.status&&!Core.transientFailure(error)){
      forceH264=true;scheduleReconnect(t("HEVC video is unavailable. Retrying with H.264."),'codec');
    }else await connectionFailure(error);
  }finally{if(epoch===connectionEpoch)connecting=false;}
}
async function connectionFailure(error){
  if(error.status===401){await logout(false);if(!token)message(error.message,true);return;}
  if(Core.transientFailure(error)){scheduleReconnect(error.message,'signaling');return;}
  closePeer();state(t("Connection failed"));
  $('overlay-title').textContent=t("Temporarily unable to connect");
  $('overlay-detail').textContent=t(error.message);message(error.message,true);
}
function renderQuality(){
  const status=streamInfo?.reason==='network'?t("Network limited · Reducing workload"):streamInfo?.reason==='device'?t("Device limited · Reducing workload"):streamInfo?.reason==='recovering'?t("Recovering stream quality"):streamInfo?.state==='refining'?t("Restoring text detail"):streamInfo?.state==='idle'?t("Static desktop · Saving bandwidth"):t("Adaptive streaming");
  $('stream-status').textContent=status;$('codec-value').textContent=videoCodec;$('encode-time').textContent=Number.isFinite(streamDiagnostics.encodeMilliseconds)?`${streamDiagnostics.encodeMilliseconds.toFixed(1)} ms`:'—';
  const display=displays.find(d=>String(d.id)===$('display').value);
  $('source-size').textContent=display?`${display.width} × ${display.height}`:'—';
  $('capture-size').textContent=captureInfo.width?`${captureInfo.width} × ${captureInfo.height}`:'—';
  const low=captureInfo.width&&display&&$('quality').value==='native'&&captureInfo.width* captureInfo.height<Math.min(display.width*display.height,3840*2160)*.45;
  $('quality-warning').hidden=!low;$('quality-warning').textContent=t("Capture is below the selected quality limit, possibly due to browser H.264 negotiation. Try updating the browser or using Vela Connect.");
}
async function updateStats(current,epoch){
  if(current.connectionState!=='connected')return;const report=await current.getStats();if(epoch!==connectionEpoch)return;
  let video,rtt;report.forEach(stat=>{if(stat.type==='inbound-rtp'&&(stat.kind==='video'||stat.mediaType==='video'))video=stat;if(stat.type==='candidate-pair'&&stat.state==='succeeded'&&stat.nominated)rtt=stat.currentRoundTripTime;});
  const decoded=video?.framesDecoded;
  if(Number.isFinite(decoded)&&decoded!==lastDecodedFrames){lastDecodedFrames=decoded;lastVideoProgress=performance.now();}
  if(sessionInfo?.recovering||sessionInfo?.requiresAccountVerification)lastVideoProgress=performance.now();
  if(hevcAttempted&&!forceH264&&(performance.now()-lastVideoProgress>6000||video?.powerEfficientDecoder===false)){forceH264=true;scheduleReconnect(t("HEVC video is unavailable. Retrying with H.264."),"codec");return;}
  if(!video)return;const width=video.frameWidth||$('video').videoWidth,height=video.frameHeight||$('video').videoHeight;
  const mbps=Core.bitrate(previousStats,video),feedback=Core.receiverFeedback(previousStats,video);
  previousStats={id:video.id,timestamp:video.timestamp,bytesReceived:video.bytesReceived,framesDecoded:video.framesDecoded,framesDropped:video.framesDropped,totalDecodeTime:video.totalDecodeTime};
  $('decode-time').textContent=Number.isFinite(feedback.decodeMilliseconds)?`${feedback.decodeMilliseconds.toFixed(1)} ms`:'—';
  await sendStreamFeedback(epoch,feedback);if(epoch!==connectionEpoch)return;
  const fps=Math.round(video.framesPerSecond||0);$('received-size').textContent=width?`${width} × ${height}`:t("Waiting for video");$('fps-value').textContent=`${fps} FPS`;$('bitrate-value').textContent=mbps===null?'—':`${mbps.toFixed(1)} Mbps`;$('rtt-value').textContent=Number.isFinite(rtt)?`${Math.round(rtt*1000)} ms`:'—';
  $('stats').textContent=`${width||'—'} × ${height||'—'} · ${fps} FPS${Number.isFinite(rtt)?` · ${Math.round(rtt*1000)} ms`:''}`;
}
function scheduleReconnect(reason,kind){
  if(deliberateClose||!token)return;
  stopChannelWait();
  if(retryTimer){
    // A connected ICE transport cannot recover a closed input channel or a failed codec.
    if(retryKind!=='network'||kind==='network')return;
    cancelRetry();
  }
  const sent=release({recover:false});
  if(!sent&&kind==='network'&&control?.readyState!=='connecting')kind='control';
  connected=false;
  if(kind==='control'){
    inputAllowed=false;
    control?.close?.();pointer?.close?.();
  }
  state(t("Reconnecting"));message(reason);$('screen-overlay').hidden=false;
  $('overlay-title').textContent=t("Restoring connection");$('overlay-detail').textContent=t(reason);
  if(retryCount>=5){
    closePeer();state(t("Connection interrupted"));message(t("Automatic reconnection failed. Reconnect using the toolbar."),true);return;
  }
  const epoch=connectionEpoch,current=peer;
  retryKind=kind;
  const retry=()=>{
    if(epoch!==connectionEpoch||peer!==current||deliberateClose||!token||retryKind!==kind)return;
    if(connecting){retryTimer=setTimeout(retry,200);return;}
    cancelRetry();retryCount++;void startPeer();
  };
  retryTimer=setTimeout(retry,Math.min(10000,1500*2**retryCount));
}
async function logout(notify=true){
  hasControlled=false;
  deliberateClose=true;
  const oldToken=token;token=null;closePeer();closePanels(false);
  const epoch=connectionEpoch;
  lastSessionState=null;$('text').value='';$('lock-text').value='';
  if(notify&&oldToken){try{await fetch('/api/logout',{method:'POST',headers:{Authorization:`Bearer ${oldToken}`,'Content-Type':'application/json'},body:'{}',credentials:'omit',signal:AbortSignal.timeout(3000)});}catch{}}
  if(epoch!==connectionEpoch||token)return;
  if(document.fullscreenElement){try{await document.exitFullscreen();}catch{}}
  if(epoch!==connectionEpoch||token)return;
  document.querySelector('main').append($('message'));$('desktop').classList.remove('pseudo-fullscreen','toolbar-collapsed');$('show-toolbar').hidden=true;
  state(t("Not connected"));$('desktop').hidden=true;$('login').hidden=false;document.body.classList.remove('session');$('password').value='';$('stats').textContent='';renderBrowserTrust();
}
function renderBrowserTrust(){
  $('password').hidden=rememberedBrowser;$('password').required=!rememberedBrowser;
  $('password').closest('.login-entry').classList.toggle('remembered',rememberedBrowser);
  $('forget-device').hidden=!rememberedBrowser;
  if(rememberedBrowser)$('remember-device').checked=true;
}
function acceptBrowserLogin(result){
  if(typeof result.token!=='string'||!result.token||result.token.length>128)throw new Error(t("Invalid login response."));
  submitText=Core.textSender();token=result.token;rememberedBrowser=result.remembered===true;renderBrowserTrust();
}
async function enterDesktop(){
  const capabilities=await api('display-capabilities');virtualSupported=capabilities.virtualDisplay===true;blackoutSupported=capabilities.physicalBlackout===true;
  $('virtual-status').textContent=virtualSupported?t("An independent remote display can be created."):t("This system does not support virtual displays.");updateVirtualControls();
  if($('desktop').hidden)mousePanelChoice='auto';
  $('login').hidden=true;$('desktop').hidden=false;document.body.classList.add('session');$('desktop').append($('message'));retryCount=0;forceH264=false;layoutVideo();scheduleMouseLayout();renderQuality();await startPeer();
}
async function resumeRememberedBrowser(){
  if(!authentication)return;
  $('login-button').disabled=true;
  try{
    acceptBrowserLogin(await api('device/resume',{mode:authentication.mode,generation:authentication.generation}));
    await enterDesktop();
  }catch(error){
    if(token)await logout(true);
    if([401,404,409].includes(error.status)){rememberedBrowser=false;renderBrowserTrust();if(error.status===409)await refreshAuthentication();}
    else message(error.message,true);
  }finally{$('login-button').disabled=!authentication;}
}
$('login-form').addEventListener('submit',async event=>{
  event.preventDefault();$('login-button').disabled=true;$('remember-device').disabled=true;message();
  const wasRemembered=rememberedBrowser;
  try{
    if(!authentication)throw new Error(t("Read the host authentication method first."));
    if(rememberedBrowser){
      acceptBrowserLogin(await api('device/resume',{mode:authentication.mode,generation:authentication.generation}));
    }else{
      const password=$('password').value;$('password').value='';
      acceptBrowserLogin(await api('login',{password,mode:authentication.mode,generation:authentication.generation,rememberDevice:$('remember-device').checked}));
    }
    await enterDesktop();
  }catch(error){
    if(token)await logout(true);
    if([401,409].includes(error.status)||(wasRemembered&&error.status!==429)){rememberedBrowser=false;if(wasRemembered)$('remember-device').checked=false;renderBrowserTrust();}
    await refreshAuthentication();message(error.message,true);
  }finally{$('password').value='';$('login-button').disabled=!authentication;$('remember-device').disabled=false;}
});
async function forgetThisBrowser(){
  $('forget-device').disabled=true;
  try{await api('device/forget',{});rememberedBrowser=false;$('remember-device').checked=false;renderBrowserTrust();$('password').focus();message(t("Device forgotten. Enter the password next time."));}
  catch(error){$('remember-device').checked=rememberedBrowser;message(error.message,true);}
  finally{$('forget-device').disabled=false;}
}
$('forget-device').addEventListener('click',forgetThisBrowser);
$('remember-device').addEventListener('change',()=>{if(rememberedBrowser&&!$('remember-device').checked)void forgetThisBrowser();});
$('disconnect').addEventListener('click',()=>logout());$('reconnect').addEventListener('click',()=>{retryCount=0;startPeer();});
async function changeDisplay(displayID=Number($('display').value),fromOverview=false){
  if(displayChanging||virtualBusy||$('display').disabled||!mediaID)return;
  release();displayChanging=true;displayRevision++;losslessReceiver.reset();updateControlState();
  const epoch=connectionEpoch;
  try{
    await api('display',{mediaID,displayID,quality:$('quality').value});
    if(epoch!==connectionEpoch)return;
    $('display').value=String(displayID);captureInfo={};renderQuality();layoutVideo();
    if(fromOverview){centerView();if(activePanel==='display-panel')closePanels();}
    else message(t("Quality updated. Live dimensions appear when video arrives."));
  }catch(error){if(epoch===connectionEpoch)message(error.message);}
  finally{if(epoch===connectionEpoch){displayChanging=false;updateControlState();}}
}
$('display').addEventListener('change',()=>changeDisplay());$('quality').addEventListener('change',()=>changeDisplay());
$('release').addEventListener('click',()=>{if(release())message(t("All keys released."));});$('emergency-release').addEventListener('click',()=>{const sent=release();$('screen').blur();if(sent)message(t("Input released."));});
$('control-state').addEventListener('click',()=>{if(dragging){release();return;}if(sessionInfo?.requiresAccountVerification){openPanel('privacy-panel');return;}if(!inputAllowed)message(t("Check the session status and Accessibility access on the host Mac."));else{$('screen').focus({preventScroll:true});}});
$('view-only').addEventListener('click',()=>{release();viewOnly=!viewOnly;$('view-only').setAttribute('aria-pressed',String(viewOnly));renderTouchControls();updateControlState();});
function tapKey(code){for(const action of ['down','up'])send({type:'key',code,action,modifiers:modifiers()});}
function shortcut(codes,preserveTouches=false){
  release({preserveTouches});const down=[];for(const code of codes){down.push(code);send({type:'key',code,action:'down',modifiers:down.map(c=>modifierName[c]).filter(Boolean)});}
  for(const code of [...codes].reverse()){down.splice(down.indexOf(code),1);send({type:'key',code,action:'up',modifiers:down.map(c=>modifierName[c]).filter(Boolean)});}
}
const keyRows=[
  [['Escape','Esc'],...Array.from({length:12},(_,i)=>[`F${i+1}`,`F${i+1}`])],
  [['Backquote','`'],...Array.from({length:10},(_,i)=>[`Digit${(i+1)%10}`,`${(i+1)%10}`]),['Minus','−'],['Equal','='],['Backspace','⌫','wide-key']],
  [['Tab','Tab','wide-key'],...'QWERTYUIOP'.split('').map(k=>[`Key${k}`,k]),['BracketLeft','['],['BracketRight',']'],['Backslash','\\']],
  [['CapsLock','⇪','wide-key'],...'ASDFGHJKL'.split('').map(k=>[`Key${k}`,k]),['Semicolon',';'],['Quote',"'"],['Enter','↵','wide-key']],
  [['ShiftLeft','⇧','wide-key'],...'ZXCVBNM'.split('').map(k=>[`Key${k}`,k]),['Comma',','],['Period','.'],['Slash','/'],['ArrowUp','↑'],['Delete','Del']],
  [['ControlLeft','⌃'],['AltLeft','⌥'],['MetaLeft','⌘'],['Space',t("Space"),'space-key'],['Home','↖'],['End','↘'],['ArrowLeft','←'],['ArrowDown','↓'],['ArrowRight','→']]
];
for(const [index,row] of keyRows.entries()){
  const container=document.createElement('div');container.className=`keyboard-row${index===0?' functions':''}`;
  for(const [code,label,style] of row){const button=document.createElement('button');button.textContent=label;button.dataset.key=code;button.dataset.remoteInput='';button.className=style||'';button.title=code;button.setAttribute('aria-label',code);
    if(modifierName[code]){button.classList.add('modifier');button.setAttribute('aria-pressed','false');}
    button.addEventListener('click',()=>{if(modifierName[code]){if(heldModifiers.has(code))heldModifiers.delete(code);else heldModifiers.add(code);send({type:'key',code,action:heldModifiers.has(code)?'down':'up',modifiers:modifiers()});updateModifierButtons();}else tapKey(code);});container.append(button);
  }$('virtual-keyboard').append(container);
}
document.querySelectorAll('[data-shortcut]').forEach(button=>button.addEventListener('click',()=>shortcut(button.dataset.shortcut.split(','))));
const desktopActions={previous:{code:'ArrowLeft',label:t("Previous desktop")},next:{code:'ArrowRight',label:t("Next desktop")},overview:{code:'ArrowUp',label:t("Mission Control")},windows:{code:'ArrowDown',label:t("App windows")}};
function desktopAction(action,preserveTouches=false){
  if(!canInput()||!desktopActions[action])return;
  shortcut(['ControlLeft',desktopActions[action].code],preserveTouches);
  message(t("Sent the {0} shortcut.", t(desktopActions[action].label)));
}
document.querySelectorAll('[data-desktop-action]').forEach(button=>button.addEventListener('click',()=>desktopAction(button.dataset.desktopAction)));
$('text').addEventListener('focus',release);$('lock-text').addEventListener('focus',release);
$('text-form').addEventListener('submit',event=>{
  event.preventDefault();const locked=sessionInfo?.state==='locked',field=$(locked?'lock-text':'text'),text=field.value;
  if(locked)field.value='';
  if(!canInput()){message(t("Input is unavailable. Check the connection and Accessibility access."));return;}
  const result=submitText(text,send);
  if(result==='tooLong')message(t("This text is too long to send. Split it into smaller parts."));
  if(result==='rateLimited')message(t("Text limit reached. Wait a second and try again."));
  if(result==='sent'){field.value='';message(locked?t("Sent to the system password field. Press Enter on the remote keyboard to unlock."):t("Text sent."));}
});
function setPoint(point){lastPoint=point;$('remote-cursor').style.left=`${point.x*100}%`;$('remote-cursor').style.top=`${point.y*100}%`;}
function pointerInput(action,point=lastPoint,button=0,event={}){setPoint(point);return {type:'pointer',action,...point,button,displayID:Number($('display').value),sequence:++sequence,modifiers:modifiers(event)};}
function move(point,event={}){lastMove=pointerInput('move',point,0,event);if(!moveFrame)moveFrame=requestAnimationFrame(()=>{if(lastMove)send(lastMove,true);lastMove=null;moveFrame=null;});}
function clickAt(button){for(const action of ['down','up'])send(pointerInput(action,lastPoint,button));}
$('left-click').addEventListener('click',()=>clickAt(0));$('right-click').addEventListener('click',()=>clickAt(2));
$('drag-toggle').addEventListener('click',()=>{dragging=!dragging;send(pointerInput(dragging?'down':'up'));$('drag-toggle').setAttribute('aria-pressed',String(dragging));updateControlState();if(dragging){if(activePanel==='mouse-panel'&&$('touch-mode').value==='trackpad')$('trackpad-area').focus({preventScroll:true});else if($('desktop').classList.contains('mouse-docked'))$('screen').focus({preventScroll:true});else closePanels(true,true);}});
function renderTouchControls(){
  const trackpad=$('touch-mode').value==='trackpad';
  $('trackpad-area').hidden=!trackpad;
  $('trackpad-guide').hidden=!trackpad;
  $('desktop').classList.toggle('trackpad-open',trackpad&&activePanel==='mouse-panel');
  document.querySelectorAll('[data-touch-mode]').forEach(button=>button.setAttribute('aria-pressed',String(button.dataset.touchMode===$('touch-mode').value)));
  $('touch-help').textContent=$('touch-mode').value==='trackpad'?t("Slide to move. Tap to click."):t("Tap to point. Hold to drag.");
  $('view-only').textContent=viewOnly?t("Resume control"):t("View only");
  $('view-only').title=viewOnly?t("Resume keyboard and mouse control"):t("Switch to view only");
}
$('touch-mode').addEventListener('change',()=>{release();try{localStorage.setItem(touchModeKey,$('touch-mode').value);}catch{}renderTouchControls();scheduleMouseLayout();});
document.querySelectorAll('[data-touch-mode]').forEach(button=>button.addEventListener('click',()=>{$('touch-mode').value=button.dataset.touchMode;$('touch-mode').dispatchEvent(new Event('change'));}));
function startTouchPair(){
  const pair=Core.touchPair(touches),rect=$('surface').getBoundingClientRect();
  const fit=fitWidth();
  if(!pair||!$('video').videoWidth||!fit)return null;
  const ratio=rect.width/fit;
  return {origin:pair,width:rect.width,fitWidth:fit,local:ratio>1.02,source:Core.point(rect,pair.x,pair.y,true)};
}
function updateTouchPair(gesture){
  if(touchGesture!==gesture||gesture.finished||gesture.peak!==2||touches.size!==2)return;
  if(gesture.trackpad){
    const pair=Core.touchPair(touches);
    if(!pair)return;
    if(Math.hypot(pair.x-gesture.originX,pair.y-gesture.originY)>5||Math.abs(pair.distance-gesture.originDistance)>8)gesture.moved=true;
    if(performance.now()>=gesture.scrollAfter&&gesture.moved&&canInput()){
      gesture.committed=true;
      send({type:'scroll',deltaX:Math.max(-2000,Math.min(2000,(gesture.lastX-pair.x)*2)),
        deltaY:Math.max(-2000,Math.min(2000,(gesture.lastY-pair.y)*2)),displayID:Number($('display').value),modifiers:modifiers()});
    }
    gesture.lastX=pair.x;gesture.lastY=pair.y;
    return;
  }
  const pair=Core.touchPair(touches),view=gesture.pair;
  if(!pair||!view)return;
  if(view.origin.distance<20){gesture.pair=startTouchPair();return;}
  if(Math.abs(pair.distance-view.origin.distance)>Math.max(10,view.origin.distance*.08))view.local=true;
  if(view.local){
    const width=Math.max(Math.min(view.fitWidth,view.width),Math.min(Math.max(maxFitZoom*view.fitWidth,view.width),view.width*pair.distance/view.origin.distance));
    const fit=fitWidth();
    setGestureZoom(width/fit,{source:view.source,client:pair});
    if(!gesture.viewUpdated){gesture.viewUpdated=true;sendStreamFeedback(connectionEpoch);}
  }else if(performance.now()>=gesture.scrollAfter&&canInput()){
    send({type:'scroll',deltaX:0,deltaY:Math.max(-2000,Math.min(2000,(gesture.lastY-pair.y)*2)),displayID:Number($('display').value),modifiers:modifiers()});
  }
  gesture.lastY=pair.y;
}
function flushTouchPair(){
  if(touchFrame)cancelAnimationFrame(touchFrame);touchFrame=null;
  if(touchGesture?.trackpad&&touchGesture.peak===3){updateTouchDrag(touchGesture);return;}
  if(touchGesture?.multi)updateTouchPair(touchGesture);
}
function updateTouchDrag(gesture){
  if(touchGesture!==gesture||gesture.finished||touches.size!==3||!canInput())return;
  const points=[...touches.values()];
  const center={x:points.reduce((sum,p)=>sum+p.x,0)/3,y:points.reduce((sum,p)=>sum+p.y,0)/3};
  if(!gesture.down){
    const deltas=[...gesture.origin].map(([id,p])=>{const current=touches.get(id);return {x:current.x-p.x,y:current.y-p.y};});
    const dx=center.x-gesture.center.x,dy=center.y-gesture.center.y,distance=Math.hypot(dx,dy);
    if(distance<6||!deltas.every(p=>Math.hypot(p.x,p.y)>4&&p.x*dx+p.y*dy>0))return;
    send(pointerInput('down'));gesture.down=true;gesture.committed=true;
  }
  const rect=$('trackpad-area').getBoundingClientRect();
  move({x:Math.max(0,Math.min(1,lastPoint.x+(center.x-gesture.center.x)/Math.max(1,rect.width))),
    y:Math.max(0,Math.min(1,lastPoint.y+(center.y-gesture.center.y)/Math.max(1,rect.height)))});
  gesture.center=center;
}
function touchStart(event){
  const trackpad=event.currentTarget===$('trackpad-area');
  if(touches.size&&touchGesture?.trackpad!==trackpad){release();return;}
  touches.set(event.pointerId,{x:event.clientX,y:event.clientY});
  if(touches.size>1){
    clearTimeout(longPressTimer);
    if(touchGesture?.multi&&touchGesture.committed){
      if(touchGesture.down){if(lastMove)send(lastMove,true);lastMove=null;send(pointerInput('up'));touchGesture.down=false;}
      touchGesture.finished=true;
    }
    if(!touchGesture?.multi){
      if(touchGesture?.down||dragging)send(pointerInput('up'));
      dragging=false;$('drag-toggle').setAttribute('aria-pressed','false');
      lastMove=null;if(moveFrame)cancelAnimationFrame(moveFrame);moveFrame=null;
      touchGesture={multi:true,trackpad,peak:touches.size,scrollAfter:performance.now()+120,started:performance.now(),moved:false};updateControlState();
    }
    touchGesture.peak=Math.max(touchGesture.peak,touches.size);
    const pair=Core.touchPair(touches);
    touchGesture.lastY=[...touches.values()].reduce((sum,p)=>sum+p.y,0)/touches.size;
    if(touches.size===2&&touchGesture.peak===2){
      if(trackpad)Object.assign(touchGesture,{lastX:pair.x,originX:pair.x,originY:pair.y,originDistance:pair.distance});
      else touchGesture.pair=startTouchPair();
    }
    if(touches.size>2&&touchFrame){cancelAnimationFrame(touchFrame);touchFrame=null;}
    if(trackpad&&touches.size===3&&!touchGesture.finished){
      touchGesture.origin=new Map(touches);
      const points=[...touches.values()];
      touchGesture.center={x:points.reduce((sum,p)=>sum+p.x,0)/3,y:points.reduce((sum,p)=>sum+p.y,0)/3};
    }
    if(touches.size===4&&!touchGesture.finished)touchGesture.origin=new Map(touches);
    if(touches.size>4)touchGesture.finished=true;
    return;
  }
  const direct=!trackpad&&$('touch-mode').value==='direct',point=Core.point($('surface').getBoundingClientRect(),event.clientX,event.clientY,true);
  touchGesture={trackpad,x:event.clientX,y:event.clientY,startX:event.clientX,startY:event.clientY,moved:false,down:false,input:canInput()&&(!direct||!!Core.point($('surface').getBoundingClientRect(),event.clientX,event.clientY))};
  if(!touchGesture.input)return;
  if(direct&&point)setPoint(point);
  $('remote-cursor').hidden=false;
  longPressTimer=setTimeout(()=>{if(!touchGesture||touchGesture.moved||touchGesture.multi)return;if(touchGesture.down)send(pointerInput('up'));clickAt(2);touchGesture.long=true;touchGesture.down=false;},600);
}
function touchMove(event){
  if(!touches.has(event.pointerId)||!touchGesture)return;touches.set(event.pointerId,{x:event.clientX,y:event.clientY});
  if(touchGesture.multi){
    if(touchGesture.finished)return;
    if(touches.size===4&&touchGesture.origin){
      const action=Core.fourFingerAction(touchGesture.origin,touches,touchGesture.trackpad);
      if(action){touchGesture.finished=true;desktopAction(action,true);}
    }else if(touchGesture.trackpad&&touches.size===3&&touchGesture.peak===3){
      if(!touchFrame){const gesture=touchGesture;touchFrame=requestAnimationFrame(()=>{touchFrame=null;updateTouchDrag(gesture);});}
    }else if(touches.size===2&&touchGesture.peak===2){
      // Process both pointer updates together so parallel finger motion is not mistaken for a pinch.
      if(!touchFrame){const gesture=touchGesture;touchFrame=requestAnimationFrame(()=>{touchFrame=null;updateTouchPair(gesture);});}
    }
    return;
  }
  if(!canInput()||!touchGesture.input)return;
  const dx=event.clientX-touchGesture.x,dy=event.clientY-touchGesture.y;
  if(Math.hypot(event.clientX-touchGesture.startX,event.clientY-touchGesture.startY)>5){touchGesture.moved=true;clearTimeout(longPressTimer);}
  const direct=!touchGesture.trackpad&&$('touch-mode').value==='direct';
  if(direct&&touchGesture.moved&&!touchGesture.down&&!touchGesture.long&&!dragging){send(pointerInput('down'));touchGesture.down=true;}
  const rect=$('surface').getBoundingClientRect();let point;
  if(direct)point=Core.point(rect,event.clientX,event.clientY,true);
  else {
    const bounds=touchGesture.trackpad?$('trackpad-area').getBoundingClientRect():rect;
    point={x:Math.max(0,Math.min(1,lastPoint.x+dx/Math.max(1,bounds.width))),y:Math.max(0,Math.min(1,lastPoint.y+dy/Math.max(1,bounds.height)))};
  }
  if(point)move(point);touchGesture.x=event.clientX;touchGesture.y=event.clientY;
}
function touchEnd(event){
  clearTimeout(longPressTimer);if(!touches.has(event.pointerId))return;
  if(touches.size===2||touchGesture?.trackpad&&touches.size===3)flushTouchPair();
  if(moveFrame)cancelAnimationFrame(moveFrame);moveFrame=null;
  if(lastMove)send(lastMove,true);lastMove=null;
  touches.delete(event.pointerId);
  if(touchGesture?.multi){
    if(touchGesture.down){send(pointerInput('up'));touchGesture.down=false;}
    if(touchGesture.trackpad&&!touchGesture.finished&&touchGesture.peak===2&&!touchGesture.moved&&performance.now()-touchGesture.started<350&&canInput())clickAt(2);
    if(touchGesture.viewUpdated)sendStreamFeedback(connectionEpoch);touchGesture.finished=true;if(!touches.size)touchGesture=null;return;
  }
  if(canInput()&&touchGesture?.input&&!touchGesture.multi&&!touchGesture.long){if(touchGesture.down)send(pointerInput('up'));else if(!touchGesture.moved&&!dragging)clickAt(0);}
  if(!touches.size)touchGesture=null;
}
const trackpadArea=$('trackpad-area');
trackpadArea.addEventListener('pointerdown',event=>{
  if(trackpadArea.hidden||!canInput()||event.pointerType==='mouse'&&event.button!==0)return;
  event.preventDefault();trackpadArea.focus({preventScroll:true});trackpadArea.setPointerCapture(event.pointerId);touchStart(event);
});
trackpadArea.addEventListener('pointermove',event=>{if(touches.has(event.pointerId)){event.preventDefault();touchMove(event);}});
trackpadArea.addEventListener('pointerup',event=>{event.preventDefault();touchEnd(event);scheduleMouseLayout();});
trackpadArea.addEventListener('pointercancel',release);
trackpadArea.addEventListener('lostpointercapture',event=>{if(touches.has(event.pointerId))release();});
trackpadArea.addEventListener('contextmenu',event=>event.preventDefault());
trackpadArea.addEventListener('keydown',event=>{if(event.code==='Space'&&canInput()){event.preventDefault();if(!event.repeat)clickAt(0);}});
$('screen').addEventListener('pointerdown',event=>{
  if(activePanel==='display-panel'){event.preventDefault();closePanels();return;}
  if(event.pointerType==='touch'){
    if(!connected||sessionInfo?.recovering||sessionInfo?.requiresAccountVerification||sessionInfo?.state==='unavailable')return;
    event.preventDefault();if(activePanel&&!$('desktop').matches('.mouse-docked, .keyboard-docked')){release();closePanels(false,true);}$('screen').focus({preventScroll:true});$('screen').setPointerCapture(event.pointerId);touchStart(event);return;
  }
  if(!canInput())return;const point=Core.point($('surface').getBoundingClientRect(),event.clientX,event.clientY);if(!point)return;
  event.preventDefault();if(activePanel&&!$('desktop').matches('.mouse-docked, .keyboard-docked')){release();closePanels(false,true);}$('screen').focus({preventScroll:true});$('screen').setPointerCapture(event.pointerId);
  $('remote-cursor').hidden=true;mouseButtons.add(event.button);send(pointerInput('down',point,Math.min(2,event.button),event));
});
$('screen').addEventListener('pointermove',event=>{
  if(event.pointerType==='touch'){if(touches.has(event.pointerId)){event.preventDefault();touchMove(event);}return;}
  const point=Core.point($('surface').getBoundingClientRect(),event.clientX,event.clientY,mouseButtons.size>0);if(point)move(point,event);
});
$('screen').addEventListener('pointerup',event=>{
  if(event.pointerType==='touch'){event.preventDefault();touchEnd(event);return;}
  if(!mouseButtons.has(event.button))return;mouseButtons.delete(event.button);const point=Core.point($('surface').getBoundingClientRect(),event.clientX,event.clientY,true);if(point)send(pointerInput('up',point,Math.min(2,event.button),event));
});
$('screen').addEventListener('pointerup',scheduleMouseLayout);
$('screen').addEventListener('pointercancel',release);$('screen').addEventListener('lostpointercapture',event=>{if(mouseButtons.size||touches.has(event.pointerId))release();});
$('screen').addEventListener('contextmenu',event=>event.preventDefault());
$('screen').addEventListener('wheel',event=>{
  const scale=event.deltaMode===1?16:event.deltaMode===2?500:1;
  if(event.altKey&&!event.ctrlKey&&!event.metaKey){event.preventDefault();release();$('screen').scrollBy(event.deltaX*scale,event.deltaY*scale);return;}
  if(!canInput()||event.ctrlKey||event.metaKey)return;event.preventDefault();const point=Core.point($('surface').getBoundingClientRect(),event.clientX,event.clientY);if(point)send(pointerInput('move',point,0,event));
  send({type:'scroll',deltaX:Math.max(-2000,Math.min(2000,event.deltaX*scale)),deltaY:Math.max(-2000,Math.min(2000,event.deltaY*scale)),displayID:Number($('display').value),modifiers:modifiers(event)});
},{passive:false});
$('screen').addEventListener('keydown',event=>{
  if(event.ctrlKey&&event.altKey&&event.shiftKey){event.preventDefault();release();$('screen').blur();message(t("Keyboard and mouse released. Click the screen to resume."));return;}
  if(event.isComposing||event.key==='Process')return;if(event.key==='Escape'&&document.fullscreenElement){release();return;}
  if(!canInput())return;event.preventDefault();heldKeys.add(event.code);send({type:'key',action:'down',code:event.code,modifiers:modifiers(event)});
});
$('screen').addEventListener('keyup',event=>{if(!heldKeys.has(event.code))return;event.preventDefault();heldKeys.delete(event.code);send({type:'key',action:'up',code:event.code,modifiers:modifiers(event)});});
$('screen').addEventListener('blur',release);
document.addEventListener('keydown',event=>{if(event.key==='Escape'&&activePanel){event.preventDefault();release();closePanels(true,true);}});
window.addEventListener('blur',release);document.addEventListener('visibilitychange',()=>{if(document.hidden)release();else scheduleMouseLayout();syncDisplayPreviews();});window.addEventListener('pagehide',()=>{stopDisplayPreviews();closePeer();});
window.addEventListener('pageshow',event=>{if(event.persisted&&token)void startPeer();});
VelaI18n.ready.then(async()=>{VelaI18n.apply();renderTouchControls();updateControlState();await refreshAuthentication();await resumeRememberedBrowser();});
window.addEventListener('vela-language-change',()=>{
  if(displays.length)setDisplays(displays,$('display').value);
  if(authentication?.mode==='macOSAccount')$('password-label').textContent=t('Password for {0}',authentication.account);
  updateControlState();updateVirtualSummary();updateFullscreen();renderQuality();renderTouchControls();if(connected)renderSessionOverlay();});

// Decorative login scene. Its clock stops while the page or login is hidden.
(()=>{
  const canvas=document.getElementById('login-backdrop'),metadata=document.getElementById('login-companion-data');
  const motion=document.getElementById('login-companion-motion'),eyes=[...document.querySelectorAll('.login-companion-eye')];
  if(!canvas||!metadata||!motion||eyes.length!==2)return;
  let geometry;try{geometry=JSON.parse(metadata.textContent);}catch{return;}
  const context=canvas.getContext('2d'),mood=geometry.mood,face=geometry.face;
  const mask=document.createElement('canvas'),dither=document.createElement('canvas');
  const side=160;mask.width=mask.height=dither.width=dither.height=side;
  const maskContext=mask.getContext('2d',{willReadFrequently:true}),ditherContext=dither.getContext('2d');
  const bodyPath=new Path2D(document.getElementById('login-companion-body').getAttribute('d'));
  const pixels=ditherContext?.createImageData(side,side);
  const thresholds=[0,8,2,10,12,4,14,6,3,11,1,9,15,7,13,5];
  const reduced=matchMedia('(prefers-reduced-motion: reduce)');
  const contrast=matchMedia('(prefers-contrast: more)'),forced=matchMedia('(forced-colors: active)');
  const transparent=matchMedia('(prefers-reduced-transparency: reduce)');
  const clamp=value=>Math.max(0,Math.min(1,value));
  const step=Math.min(1.2,Math.max(.75,(mood.holdSeconds[0]+mood.holdSeconds[1])/4));
  const duration=Math.max(3.6,mood.eyes.length*step+.6);
  const blinkPeriod=Math.min(5.5,Math.max(2.6,(mood.blinkSeconds[0]+mood.blinkSeconds[1])/2));
  let frame=0,elapsed=0,lastStamp=0,lastPaint=-Infinity;

  // Match the native companion's idle pose, eye interpolation, and blink timing.
  function poseAt(time,still){
    const phase=(time%duration)/step,index=Math.min(mood.eyes.length-1,Math.floor(phase));
    const from=still?mood.eyes[0]:mood.eyes[index>0?index-1:mood.eyes.length-1];
    const to=still?mood.eyes[0]:mood.eyes[index];
    const progress=Math.floor(phase)>=mood.eyes.length?1:Math.min(1,(phase-Math.floor(phase))/.48);
    const blend=still?1:clamp(1-Math.exp(-7*progress)*Math.cos(7*progress));
    const blink=time%blinkPeriod,lid=still||blink>=.24?1:Math.max(.06,Math.abs(blink-.12)/.12);
    const wink=!still&&time%11.3>10.95?Math.floor(time/11.3)%2:-1;
    const squash=still?1:1+Math.sin(time*2.1)*.016,rotation=still?0:Math.sin(time*.9)*.04;
    const bounce=still?0:Math.sin(time*1.8)*.016*260.54;
    const gazeX=still?0:Math.sin(time*.65)*3,gazeY=still?0:Math.cos(time*.45)*2;
    const paths=[];
    for(let eye=0;eye<2;eye++){
      const points=geometry.eyes[from][eye].map((point,i)=>point.map((value,axis)=>value+(geometry.eyes[to][eye][i][axis]-value)*blend));
      const center=points.reduce((sum,point)=>[sum[0]+point[0]/points.length,sum[1]+point[1]/points.length],[0,0]);
      const eyeLid=eye===wink?Math.min(lid,.12):lid,offset=eye===0?-28.5+(face.leftDX||0):28.5;
      paths.push(points.map((point,i)=>{
        const x=114.27+face.x+offset*face.sx*1.18+(point[0]-center[0])*.96*face.eye+gazeX;
        const y=103+face.y+(point[1]-center[1])*.92*face.eye*face.sy*eyeLid+gazeY;
        return `${i?'L':'M'}${x.toFixed(3)} ${y.toFixed(3)}`;
      }).join(' ')+' Z');
    }
    return {squash,rotation,bounce,paths};
  }

  function paintPet(pose){
    motion.setAttribute('transform',`translate(114.27 ${114.27+pose.bounce}) rotate(${pose.rotation*180/Math.PI}) scale(${pose.squash} ${1/pose.squash}) translate(-114.27 -114.27)`);
    eyes.forEach((eye,index)=>eye.setAttribute('d',pose.paths[index]));
  }

  // Rasterize the same silhouette, transform, and eye paths as the foreground.
  function paintBackdrop(pose){
    if(!context||!maskContext||!ditherContext||contrast.matches||forced.matches||transparent.matches)return;
    maskContext.setTransform(1,0,0,1,0,0);maskContext.clearRect(0,0,side,side);
    maskContext.scale(side/260.54,side/260.54);maskContext.translate(16,16);
    maskContext.translate(114.27,114.27+pose.bounce);maskContext.rotate(pose.rotation);
    maskContext.scale(pose.squash,1/pose.squash);maskContext.translate(-114.27,-114.27);
    maskContext.fillStyle='#fff';maskContext.fill(bodyPath);
    maskContext.fillStyle='#000';pose.paths.forEach(path=>maskContext.fill(new Path2D(path)));
    const source=maskContext.getImageData(0,0,side,side).data,output=pixels.data;
    for(let y=0;y<side;y++){
      for(let x=0;x<side;x++){
        const offset=(y*side+x)*4,nx=(x-side/2)/(side/2),ny=(y-side/2)/(side/2);
        const light=clamp(.55-.4*nx-.28*ny);
        const density=.22+.32*light+.1*Math.sqrt(Math.max(0,1-nx*nx-ny*ny));
        const visible=source[offset]>127&&source[offset+3]>127&&density>(thresholds[(y%4)*4+x%4]+.5)/16;
        output[offset]=153;output[offset+1]=183;output[offset+2]=184;output[offset+3]=visible?26:0;
      }
    }
    ditherContext.putImageData(pixels,0,0);
    context.fillStyle='#293943';context.fillRect(0,0,canvas.width,canvas.height);
    context.imageSmoothingEnabled=false;
    const size=Math.min(820,innerWidth*.94,innerHeight*1.04);
    const sx=canvas.width/innerWidth,sy=canvas.height/innerHeight;
    context.drawImage(dither,(innerWidth-size)/2*sx,(innerHeight*.53-size/2)*sy,size*sx,size*sy);
  }

  function tick(stamp){
    if(lastStamp)elapsed+=Math.min(.1,(stamp-lastStamp)/1000);
    lastStamp=stamp;
    if(stamp-lastPaint>=40){const pose=poseAt(elapsed,false);paintPet(pose);paintBackdrop(pose);lastPaint=stamp;}
    frame=requestAnimationFrame(tick);
  }
  function synchronize(){
    cancelAnimationFrame(frame);frame=0;lastStamp=0;lastPaint=-Infinity;
    if(document.hidden||document.body.classList.contains('session'))return;
    const still=reduced.matches||contrast.matches||forced.matches||transparent.matches;
    const pose=poseAt(still?0:elapsed,still);paintPet(pose);paintBackdrop(pose);
    if(!still)frame=requestAnimationFrame(tick);
  }
  function resize(){
    canvas.width=Math.min(1600,innerWidth);canvas.height=Math.min(1000,innerHeight);synchronize();
  }
  for(const preference of [reduced,contrast,forced,transparent])preference.addEventListener('change',synchronize);
  new MutationObserver(synchronize).observe(document.body,{attributes:true,attributeFilter:['class']});
  document.addEventListener('visibilitychange',synchronize);
  window.addEventListener('pagehide',()=>{cancelAnimationFrame(frame);frame=0;});
  window.addEventListener('pageshow',synchronize);window.addEventListener('resize',resize);
  resize();
})();
