// Load on the loopback mock server after runLocalizationChecks().
window.runReconnectChecks=async()=>{
  if(!window.__sessionFixture||!token||peer!==window.__peer)throw Error("An authenticated mock peer is required");
  const results=[],originalFetch=window.fetch,originalTimeout=window.setTimeout;
  const assert=(value,label)=>{if(!value)throw Error(label);results.push(label);};
  const pause=ms=>new Promise(resolve=>originalTimeout(resolve,ms));
  const until=async predicate=>{
    for(let i=0;i<250;i++){if(predicate())return;await pause(20);}
    throw Error("Timed out waiting for mock connection");
  };
  const offers=()=>__requests.filter(path=>path==='offer').length;
  const change=state=>{peer.connectionState=state;peer.onconnectionstatechange();};
  const delays=[];
  window.setTimeout=(callback,ms,...args)=>{
    if([1500,3000,6000,10000].includes(ms)){delays.push(ms);ms=25;}
    return originalTimeout(callback,ms,...args);
  };
  try{
    const first=peer,before=offers();
    change('disconnected');change('connected');
    await pause(80);
    assert(peer===first&&offers()===before&&retryTimer===null&&canInput(),'brief interruption keeps the peer');
    const stale=control.onclose;
    let attempts=0;
    window.fetch=async(path,options)=>{
      if(path==='/api/displays'&&++attempts===1)return Response.json({}, {status:503});
      return originalFetch(path,options);
    };
    change('disconnected');
    await until(()=>attempts===2&&!connecting&&canInput());
    assert(peer!==first&&retryTimer===null&&retryCount===0,'a temporary 503 retries and resets on a healthy poll');
    $('lock-text').value='unsent';
    const start=__inputs.length;
    stale();
    assert($('lock-text').value==='unsent'&&__inputs.length===start&&!retryTimer,'a stale close cannot release or clear current input');
    const second=peer;
    control.readyState='closed';control.onclose();
    change('connected');
    assert(!canInput()&&retryTimer!==null&&!$('lock-text').value,'the video cannot cancel a channel repair');
    await until(()=>peer!==second&&!connecting&&canInput());
    const opening=peer;
    pointer.readyState='connecting';change('connected');
    assert(!canInput()&&channelTimer!==null,'a half-open handshake cannot enable control');
    pointer.readyState='open';pointer.onopen();await pause(60);
    assert(canInput()&&channelTimer===null&&peer===opening,'opening both channels cancels the deadline');
    control.readyState='connecting';change('connected');
    await until(()=>peer!==opening&&!connecting&&canInput());
    assert(channelTimer===null&&!retryTimer,'a stalled control handshake is replaced after its deadline');
    const third=peer;
    $('text').value='unsent';
    control.bufferedAmount=65536;
    $('text-form').requestSubmit();await pause(0);
    assert($('text').value==='unsent'&&!canInput()&&retryTimer!==null,'congested input keeps the unsent text');
    await until(()=>peer!==third&&!connecting&&canInput());
    assert($('text').value==='unsent'&&!__inputs.slice(start).some(input=>input.type==='text'),'text is never automatically replayed');
    const sentBefore=__inputs.filter(input=>input.type==='text').length;
    $('text').value='\u754c'.repeat(2730);$('text-form').requestSubmit();
    $('text').value='abc';$('text-form').requestSubmit();
    assert($('text').value==='abc'&&__inputs.filter(input=>input.type==='text').length===sentBefore+1&&!retryTimer,
      'the rolling text limit keeps ordinary input for an explicit retry');
    const fourth=peer;
    heldKeys.add('ShiftLeft');mouseButtons.add(0);
    control.send=()=>{throw Error('Channel closed');};
    window.dispatchEvent(new Event('blur'));await pause(0);
    assert(!heldKeys.size&&!mouseButtons.size&&retryTimer!==null,'a failed blur release clears local input and recovers');
    await until(()=>peer!==fourth&&!connecting&&canInput());
    const fifth=peer;
    change('disconnected');
    scheduleReconnect('Codec fallback','codec');change('connected');
    assert(retryKind==='codec'&&!canInput(),'network recovery cannot cancel a forced codec retry');
    await until(()=>peer!==fifth&&!connecting&&canInput());

    attempts=0;
    window.fetch=async(path,options)=>{
      if(path==='/api/displays'&&++attempts===1){
        return {ok:true,status:200,json:async()=>{throw new DOMException('Timed out','TimeoutError');}};
      }
      return originalFetch(path,options);
    };
    change('disconnected');
    await until(()=>attempts===2&&!connecting&&canInput());
    assert(!retryTimer&&!retryCount,'a response body timeout retries successfully');

    const physical=[1,2].map(id=>({id,name:'Main Display',width:1920,height:1080}));
    window.__displayOverviewFixture={physical,selected:1,virtual:false};
    setDisplays(physical,1);
    let finishPoll;
    window.fetch=async(path,options)=>{
      const response=await originalFetch(path,options);
      if(path==='/api/poll'&&!finishPoll)await new Promise(resolve=>{finishPoll=resolve;});
      return response;
    };
    await until(()=>finishPoll);
    await changeDisplay(2);finishPoll();await pause(60);
    assert($('display').value==='2'&&canInput(),'a late poll cannot undo a completed display switch');
    window.__displayOverviewFixture=null;

    let finishUnauthorized;
    window.fetch=async(path,options)=>{
      if(path==='/api/poll'&&!finishUnauthorized){
        await new Promise(resolve=>{finishUnauthorized=resolve;});
        return Response.json({},{status:401});
      }
      return originalFetch(path,options);
    };
    await until(()=>finishUnauthorized);
    await startPeer();
    const replacement=peer;
    finishUnauthorized();await pause(60);
    assert(peer===replacement&&token&&canInput()&&!retryTimer,'an old 401 cannot disconnect the new peer');

    let finishLogout;
    window.fetch=async(path,options)=>{
      if(path==='/api/logout')await new Promise(resolve=>{finishLogout=resolve;});
      return originalFetch(path,options);
    };
    const ending=logout();
    await until(()=>finishLogout);
    acceptBrowserLogin({token:'replacement'});await enterDesktop();
    finishLogout();await ending;
    assert(!$('desktop').hidden&&token&&canInput(),'a delayed logout cannot hide a newer session');

    attempts=0;delays.length=0;
    window.fetch=async(path,options)=>{
      if(path==='/api/displays'){attempts++;return new Response('',{status:502});}
      return originalFetch(path,options);
    };
    change('disconnected');
    await until(()=>attempts===5&&!connecting&&retryTimer===null);
    assert(delays.join(',')==='1500,3000,6000,10000,10000'&&!peer,'repeated gateway failures exhaust the bounded backoff');
    for(const status of [403,401]){
      window.fetch=async(path,options)=>path==='/api/displays'?Response.json({},{status}):originalFetch(path,options);
      retryCount=0;await startPeer();
      assert(!retryTimer&&!canInput()&&!!token===(status===403),'permanent failure stops retry '+status);
    }
    return {passed:results.length,results};
  }finally{
    window.fetch=originalFetch;window.setTimeout=originalTimeout;window.__displayOverviewFixture=null;
  }
};
