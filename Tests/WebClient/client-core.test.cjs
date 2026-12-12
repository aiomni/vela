const test=require('node:test');const assert=require('node:assert/strict');
const core=require('../../Sources/RemoteServer/Web/client-core.js');
test('All virtual display presets work with and without HiDPI, including phone portrait modes',()=>{
 const fs=require('node:fs'),path=require('node:path');
 const html=fs.readFileSync(path.resolve(__dirname,'../../Sources/RemoteServer/Web/index.html'),'utf8');
 const select=html.match(/<select id="virtual-preset">([\s\S]*?)<\/select>/)[1];
 const presets=[...select.matchAll(/<option value="(\d+),(\d+)"/g)].map(match=>({width:Number(match[1]),height:Number(match[2])}));
 assert.equal(presets.length,18);
 assert.ok(presets.filter(p=>p.height>p.width).length>=10);
 for(const preset of presets)for(const hiDPI of [true,false])assert.equal(core.validVirtualDisplay({...preset,hiDPI}),true,JSON.stringify({...preset,hiDPI}));
 assert.match(select,/<option value="3840,2160" selected>/);
});
test('Virtual display validation rotates the HiDPI minimum without exceeding the pixel budget',()=>{
 for(const [width,height,hiDPI] of [[960,1280,true],[1080,2400,true],[1280,960,true],[720,1600,false],[2160,3840,true]]){
  assert.equal(core.validVirtualDisplay({width,height,hiDPI}),true);
 }
 for(const [width,height,hiDPI] of [[958,1280,true],[960,1278,true],[720,1600,true],[1280,958,true],[1081,2400,false],[3840,3840,false],[640,480,true],[Infinity,1920,false]]){
  assert.equal(core.validVirtualDisplay({width,height,hiDPI}),false);
 }
});
test('Four-finger desktop gestures require four coherent fingers and reject ambiguous motion',()=>{
 const origin=new Map(Array.from({length:4},(_,i)=>[i,{x:100+i*35,y:300}]));
 const moved=(dx,dy)=>new Map([...origin].map(([id,p])=>[id,{x:p.x+dx,y:p.y+dy}]));
 assert.equal(core.fourFingerAction(origin,moved(-80,5)),'next');
 assert.equal(core.fourFingerAction(origin,moved(80,-5)),'previous');
 assert.equal(core.fourFingerAction(origin,moved(5,-80)),'overview');
 for(const [dx,dy] of [[0,80],[30,0],[60,60],[0,0]])assert.equal(core.fourFingerAction(origin,moved(dx,dy)),null);
 const partial=moved(-80,0);partial.set(0,origin.get(0));assert.equal(core.fourFingerAction(origin,partial),null);
 const pinch=moved(80,0);pinch.set(0,{x:20,y:300});assert.equal(core.fourFingerAction(origin,pinch),null);
 const missing=moved(-80,0);missing.delete(0);assert.equal(core.fourFingerAction(origin,missing),null);
 const extra=moved(-80,0);extra.set(4,{x:200,y:300});assert.equal(core.fourFingerAction(origin,extra),null);
});
test('Retina pixel mapping and fit preserve aspect ratio without inventing detail',()=>{
  assert.deepEqual(core.surfaceSize(3840,2160,1280,800,'fit',2),{width:1280,height:720});
  assert.deepEqual(core.surfaceSize(3840,2160,1280,800,'1',2),{width:1920,height:1080});
  assert.deepEqual(core.surfaceSize(3840,2160,1280,800,'2',2),{width:3840,height:2160});
  assert.deepEqual(core.surfaceSize(3840,2160,1280,800,'4',2),{width:7680,height:4320});
  assert.deepEqual(core.point({left:10,top:50,width:1920,height:1080},970,590),{x:.5,y:.5});
  assert.equal(core.point({left:10,top:50,width:1920,height:1080},9,590),null);
  assert.deepEqual(core.point({left:10,top:50,width:1920,height:1080},0,2000,true),{x:0,y:1});
});
test('Detail zoom preserves source quality while fit mode budgets for the viewport',()=>{
 assert.deepEqual(core.viewportFeedback(1280,800,2,'fit'),{viewportWidth:2560,viewportHeight:1600});
 for(const zoom of ['1','1.5','2','4'])assert.deepEqual(core.viewportFeedback(1280,800,2,zoom),{});
 assert.deepEqual(core.viewportFeedback(10000,10000,4,'fit'),{viewportWidth:16384,viewportHeight:16384});
});
test('Upgrade only verified H264 receive profiles in packetization mode 1',()=>{
 const sdp='v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=fmtp:111 profile-level-id=42e01f\r\nm=video 9 UDP/TLS/RTP/SAVPF 108 109 110 111\r\na=rtpmap:108 H264/90000\r\na=fmtp:108 profile-level-id=42e01f;packetization-mode=1\r\na=rtpmap:109 H264/90000\r\na=fmtp:109 profile-level-id=64001f;packetization-mode=1\r\na=rtpmap:110 H264/90000\r\na=fmtp:110 profile-level-id=42e01f;packetization-mode=0\r\na=rtpmap:111 VP9/90000\r\na=fmtp:111 profile-level-id=42e01f;packetization-mode=1\r\n';
 assert.equal(core.upgradeH264SDP(sdp,[]),sdp);
 const result=core.upgradeH264SDP(sdp,['42e0','6400']);
 assert.match(result,/fmtp:108 profile-level-id=42e034/);assert.match(result,/fmtp:109 profile-level-id=640034/);
 assert.match(result,/fmtp:110 profile-level-id=42e01f/);assert.match(result,/fmtp:111 profile-level-id=42e01f/);
 assert.equal((result.match(/profile-level-id=42e034/g)||[]).length,1);
});
test('Received bitrate uses byte deltas and resets safely after reconnect',()=>{
 assert.equal(core.bitrate(null,{timestamp:1000,bytesReceived:100000}),null);
 assert.equal(core.bitrate({timestamp:1000,bytesReceived:100000},{timestamp:2000,bytesReceived:1100000}),8);
 assert.equal(core.bitrate({timestamp:2000,bytesReceived:1100000},{timestamp:3000,bytesReceived:10}),null);
});

// The boundary values exercise both sides of each rule and their intersections.
test('virtual display limits agree with the logical-size contract across adjacent dimensions', () => {
  const boundary = [480, 640, 960, 1080, 1280, 1920, 2160, 3840];
  const sizes = boundary.flatMap(size => [-2, -1, 0, 1, 2].map(delta => size + delta));
  for (const width of sizes) for (const height of sizes) for (const hiDPI of [false, true]) {
    const logicalShort = Math.min(width, height) / 2;
    const logicalLong = Math.max(width, height) / 2;
    const backingEligible = width >= 640 && height >= 480 && Math.max(width, height) <= 3840 &&
      width * height <= 8_294_400 && width % 2 === 0 && height % 2 === 0;
    assert.equal(core.validVirtualDisplay({width, height, hiDPI}),
      backingEligible && (!hiDPI || logicalShort >= 480 && logicalLong >= 640), `${width}x${height}, HiDPI=${hiDPI}`);
  }
});

test('four-finger gestures ignore finger order and origin, and require every finger to participate', () => {
  const cases = [[-1, 0, 'next'], [1, 0, 'previous'], [0, -1, 'overview'], [0, 1, 'windows']];
  const reverse = contacts => new Map([...contacts].reverse());
  for (const [dx, dy, expected] of cases) for (const shift of [-1000, 0, 720]) for (const distance of [60, 61, 90, 160]) {
    const origin = new Map([4, 9, 18, 40].map((id, i) => [id, {x: shift + i * 17, y: -shift + i * 12}]));
    const current = new Map([...origin].map(([id, p], i) => [id, {
      x: p.x + dx * distance + dy * (i - 2), y: p.y + dy * distance + dx * (i - 2)
    }]));
    const context = `${expected}, distance ${distance}, origin ${shift}`;
    assert.equal(core.fourFingerAction(origin, reverse(current), true), expected, context);
    assert.equal(core.fourFingerAction(reverse(origin), current), dy === 1 ? null : expected, context);
    for (const [id, resting] of origin) {
      const partial = new Map(current).set(id, resting);
      assert.equal(core.fourFingerAction(origin, partial, true), null, `${context}, stationary contact ${id}`);
      partial.delete(id);
      partial.set(99, current.get(id));
      assert.equal(core.fourFingerAction(origin, partial, true), null, `${context}, changed contact ${id}`);
    }
  }
});

test('fit and retina zoom preserve aspect ratio and pointer coordinates across orientations', () => {
  const close = (a, b, label) => assert.ok(Math.abs(a - b) < 1e-8, `${label}: ${a} != ${b}`);
  for (const [width, height] of [[1920, 1080], [2160, 3840], [5120, 1440], [2056, 1329]]) {
    for (const [availableWidth, availableHeight] of [[320, 568], [844, 390], [1000, 1000], [1440, 920]]) {
      for (const dpr of [1, 1.25, 2, 3]) for (const zoom of ['fit', '1', '2', '4']) {
        const context = `${width}x${height}, ${availableWidth}x${availableHeight}, DPR ${dpr}, zoom ${zoom}`;
        const size = core.surfaceSize(width, height, availableWidth, availableHeight, zoom, dpr);
        close(size.width / size.height, width / height, context);
        if (zoom === 'fit') {
          assert.ok(size.width <= availableWidth + 1e-8 && size.height <= availableHeight + 1e-8, context);
          close(Math.min(availableWidth - size.width, availableHeight - size.height), 0, context);
        } else {
          close(size.width * dpr, width * Number(zoom), context);
          assert.deepEqual(core.viewportFeedback(availableWidth, availableHeight, dpr, zoom), {}, context);
        }
        const rect = {left: -125, top: 67, ...size};
        for (const [x, y] of [[0, 0], [0.25, 0.75], [0.5, 0.5]]) {
          const point = core.point(rect, rect.left + x * rect.width, rect.top + y * rect.height);
          close(point.x, x, context);
          close(point.y, y, context);
        }
        assert.equal(core.point(rect, rect.left - 1, rect.top), null, context);
        assert.deepEqual(core.point(rect, rect.left - 1, rect.top + rect.height + 1, true), {x: 0, y: 1}, context);
      }
    }
  }
});

test('H264 level negotiation is selective and idempotent at each boundary', () => {
  for (const profile of ['42e0', '640c', '4d00']) for (const level of [0x1f, 0x33, 0x34, 0x35]) {
    for (const mode of [0, 1]) for (const codec of ['H264', 'VP9']) {
      const fmtp = `a=fmtp:98 packetization-mode=${mode};profile-level-id=${profile}`;
      const sdp = `m=audio 9 RTP/AVP 98\r\n${fmtp}1f\r\nm=video 9 RTP/AVP 98\r\na=rtpmap:98 ${codec}/90000\r\n${fmtp}${level.toString(16)}\r\n`;
      const expected = codec === 'H264' && mode === 1 && profile !== '4d00' && level < 52 ?
        sdp.replace(new RegExp(`${level.toString(16)}\\r\\n$`), '34\r\n') : sdp;
      const actual = core.upgradeH264SDP(sdp, ['42e0', '640c']);
      assert.equal(actual, expected, `${profile}, level ${level}, mode ${mode}, codec ${codec}`);
      assert.equal(core.upgradeH264SDP(actual, ['42e0', '640c']), actual);
    }
  }
});

test('wire budget includes escaping and leaves non-ASCII text intact',()=>{
 for(const value of ['a'.repeat(8192),'\u754c'.repeat(2730),'e\u0301'.repeat(2730)])assert.equal(core.textSender()(value,()=>true,0),'sent');
 for(const value of ['a'.repeat(8193),'\u754c'.repeat(2731),'"'.repeat(8192),'\\'.repeat(8192),'\u0001'.repeat(3000)])assert.equal(core.textSender()(value,()=>true,0),'tooLong');
});
test('a rolling second counts enqueued UTF-8 bytes and never resends text',()=>{
  const submit=core.textSender(),counts=[];
  const send=input=>{counts.push(input.text.length);return true;};
  assert.equal(submit('a'.repeat(8189),()=>false,0),'rejected');
  assert.equal(submit('a'.repeat(8189),send,0),'sent');
  assert.equal(submit('\u754c',send,500),'sent');
  assert.equal(submit('a',send,999),'rateLimited');
  assert.equal(submit('a',send,1000),'sent');
  assert.equal(submit('a'.repeat(8189),send,1250),'rateLimited');
  assert.equal(submit('a'.repeat(8189),send,1500),'sent');
  assert.deepEqual(counts,[8189,1,1,8189]);
});
test('only transient signaling failures can retry',()=>{
 for(const status of [408,429,500,503,599])assert.ok(core.transientFailure({status}));
 for(const status of [200,400,401,403,404,409])assert.ok(!core.transientFailure({status}));
 assert.ok(core.transientFailure({name:'TimeoutError'}));
 assert.ok(core.transientFailure({network:true}));
 assert.ok(!core.transientFailure(new Error('Invalid response')));
});
test('control channel closure, backpressure and thrown sends never report success',()=>{
 const input={type:'release'},sent=[];
 const channel={readyState:'open',bufferedAmount:65535,send:data=>sent.push(JSON.parse(data))};
 assert.ok(core.enqueueInput(channel,input));
 assert.ok(!core.enqueueInput({...channel,bufferedAmount:65536},input));
 assert.ok(!core.enqueueInput({...channel,readyState:'closing'},input));
 assert.ok(!core.enqueueInput({...channel,send(){throw Error('Closed');}},input));
 assert.deepEqual(sent,[input]);
});
