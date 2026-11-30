// Run each exported participant in its own browser context.
const { inspect } = require('node:util');
const fs = require('node:fs');
const REQUEST_FAILURE_LIMIT=32;
const REQUEST_TEXT_LIMIT=256;
const PHASES=new Set(['startup','navigation','departure','result','state','socket-drain','final']);
function readRequest(request,name) {
  try {return request[name]();} catch {return undefined;}
}
function requestFailure(request,phase) {
  let origin='unknown',path='unknown',failure='unknown';
  const raw=readRequest(request,'url');
  if(typeof raw==='string' && raw.length<=4096) {
    try {
      const url=new URL(raw);
      if(['http:','https:','ws:','wss:'].includes(url.protocol)) {
        origin=url.origin.slice(0,REQUEST_TEXT_LIMIT);
        path=url.pathname.slice(0,REQUEST_TEXT_LIMIT);
      }
    } catch {}
  }
  const method=readRequest(request,'method'),resource=readRequest(request,'resourceType');
  try {
    const text=readRequest(request,'failure')?.errorText;
    if(typeof text==='string' && /^(?:net::ERR_[A-Z0-9_]{1,64}|NS_(?:BINDING|ERROR)_[A-Z0-9_]{1,64})$/.test(text)) failure=text;
  } catch {}
  let observedPhase='unknown';
  try {const value=phase();if(PHASES.has(value)) observedPhase=value;} catch {}
  return {origin,path,method:['GET','POST','PUT','PATCH','DELETE','HEAD','OPTIONS','CONNECT','TRACE'].includes(method)?method:'unknown',
    resourceType:['document','stylesheet','image','media','font','script','texttrack','xhr','fetch','eventsource','websocket','manifest','other']
      .includes(resource)?resource:'unknown',
    failure,phase:observedPhase};
}
function observeErrors(page,errors,isTearingDown,diagnostics) {
  page.on('pageerror', error => errors.push(error.message));
  page.on('console', message => {if (message.type() === 'error') errors.push(message.text());});
  page.on('requestfailed', request => {
    if(isTearingDown()) return;
    errors.push('browser request failed');
    // Diagnostic access must never bypass the original fatal observation.
    try {
      if(Array.isArray(diagnostics?.requestFailures) && diagnostics.requestFailures.length<REQUEST_FAILURE_LIMIT) {
        diagnostics.requestFailures.push(requestFailure(request,diagnostics.phase));
      }
    } catch {}
  });
}
function redact(text) {
  try {
    const runtime=JSON.parse(fs.readFileSync(process.argv[3],'utf8'));
    for(const name of ['viewer_token','host_token','key']) {
      if(typeof runtime[name]==='string' && runtime[name]) text=text.split(runtime[name]).join('[redacted]');
    }
  } catch {}
  return text.replace(/\b(?:proxy-)?authorization["']?\s*[:=]\s*[^\r\n]*/gi,'Authorization: [redacted]')
    .replace(/\bBearer\s+[A-Za-z0-9._~+\/-]+=*/gi,'Bearer [redacted]');
}
function reportFailure(error) {
  process.exitCode=1;
  try {console.error(redact(inspect(error,{customInspect:false,getters:false,depth:8,maxStringLength:null})));}
  catch {console.error('Browser probe failed; diagnostic unavailable.');}
}
function installViewerBridge(data) {
  window.fortressSpectatorRuntime=data;
  window.fortressSpectatorSockets=[];
  window.WebSocket=new Proxy(window.WebSocket,{construct(target,args,newTarget) {
    const socket=Reflect.construct(target,args,newTarget); window.fortressSpectatorSockets.push(socket); return socket;
  }});
  window.fortressSpectatorRequest=async(path,body,complete)=>{
    let result;
    try {
      const hold=path==='/accept' ? (data.acceptanceDelayMs ?? 0) : 0;
      const response=await window.fetch(data.control+path,{
        method:body ? 'POST' : 'GET',
        headers:{Authorization:'Bearer '+(data.host_token ?? data.viewer_token),'Content-Type':'application/json'},
        body:body || undefined,signal:AbortSignal.timeout(3000+hold),
      });
      // Chromium can report ERR_ABORTED after a no-store stream reader reaches EOF.
      result={status:response.status,body:await response.json()};
    } catch {
      result={status:0};
    }
    complete(JSON.stringify(result));
  };
}
module.exports={installViewerBridge,observeErrors,run,reportFailure};
async function run(failureSignal,registerGuard) {
  const failures=[],stopState={stopped:false,reason:undefined,forwarded:false,active:true,retired:false};
  const stop=reason=>{
    failures.push(reason);
    if(!stopState.stopped){stopState.stopped=true;stopState.reason=reason;}
  };
  const checkStopped=()=>{
    if(stopState.stopped){stopState.forwarded=true;throw stopState.reason;}
  };
  const external=failureSignal && Promise.resolve(failureSignal).then(()=>new Promise(()=>{}),stop);
  if(registerGuard)registerGuard(()=>stopState.active && !stopState.stopped);
  const { chromium } = require(process.env.FORTRESS_PLAYWRIGHT_PACKAGE);
  const runtime = JSON.parse(fs.readFileSync(process.argv[3], 'utf8'));
  const browser = await chromium.launch({headless:true, executablePath:process.env.FORTRESS_CHROMIUM_EXECUTABLE,
    args:['--no-sandbox','--use-gl=angle','--use-angle=swiftshader','--enable-unsafe-swiftshader']});
  let seats,tearingDown=false,phase='startup',result,state,departureClosed=false,viewerSocketClosed=false,published=false,version='unknown';
  const errors=[],requestFailures=[],seatedRequestFailures={host:[],remote:[]},progress={},applicationFailures={};
  const observeProgress=(page,role)=>page.on('console', message=>{
    const label=message.text().match(/^FORTRESS_SPECTATOR_STAGE ([a-z][a-z_0-9]{0,52})$/);
    if(label) progress[role]=label[1];
    const failure=message.text().match(/^FORTRESS_SPECTATOR_FAILURE (.{1,256})$/);
    if(failure) applicationFailures[role]=failure[1];
  });
  const publish=failedPhase=>{
    if(published) return;
    const report={browser:'Chromium',version,result,state,errors,requestFailures,departureClosed,viewerSocketClosed,seats};
    if(failedPhase){report.runnerFailurePhase=failedPhase;report.stages=progress;report.applicationFailures=applicationFailures;}
    if(seatedRequestFailures.host.length || seatedRequestFailures.remote.length) report.seatedRequestFailures=seatedRequestFailures;
    const output=JSON.stringify(report,(_key,value)=>typeof value==='string'?redact(value):value);
    published=true;
    process.stdout.write(output);
  };
  const deadlineError=new Error('Spectator browser deadline exceeded.');
  let watchdog;
  const deadline=new Promise(resolve=>{watchdog=setTimeout(()=>{stop(deadlineError);resolve();},70000);});
  // The owner can stop between an awaited result and the next RPC.
  const wait=async operation=>{
    const pending=Promise.resolve().then(async()=>{
      checkStopped();
      try {return await operation();}
      catch(error){
        if(!stopState.retired){failures.push(error);stopState.forwarded=true;}
        throw error;
      }
    });
    const value=await Promise.race(external?[pending,deadline,external]:[pending,deadline]);
    checkStopped();
    return value;
  };
  try {
    const context = await wait(()=>browser.newContext());
    const page = await wait(()=>context.newPage());
    observeErrors(page,errors,()=>tearingDown,{requestFailures,phase:()=>phase});
    observeProgress(page,'viewer');
    const fault=runtime.browser_fault;
    const rejection=['initial-state','room-identity'].includes(fault);
    const hold=Number(process.env.FORTRESS_ACCEPT_DELAY_MS ?? 0);
    const acceptanceDelayMs=Number.isSafeInteger(hold) && hold>=1 && hold<=5000 ? hold : 0;
    const viewer={role:'viewer',endpoint:runtime.endpoint,control:runtime.control,viewer_token:runtime.viewer_token,
      browser_fault:fault,acceptanceDelayMs,late_signal:runtime.late_signal};
    await wait(()=>page.addInitScript(installViewerBridge,viewer));
    let host,remote,seatWork;
    const seatErrors={host:[],remote:[]};
    if(runtime.session){
      const seating={endpoint:runtime.endpoint,browser_fault:fault,session:runtime.session,late_signal:runtime.late_signal};
      const openSeat=async(role,data)=>{
        const seatContext=await wait(()=>browser.newContext());
        const seat=await wait(()=>seatContext.newPage());
        observeErrors(seat,seatErrors[role],()=>tearingDown,{requestFailures:seatedRequestFailures[role],phase:()=>phase});
        observeProgress(seat,role);
        await wait(()=>seat.addInitScript(installViewerBridge,{...seating,...data,role}));
        await wait(()=>seat.goto(process.argv[2]+'/index.html'));
        return seat;
      };
      phase='navigation';
      host=await openSeat('host',{control:runtime.control,key:runtime.key,identity:runtime.identity,host_token:runtime.host_token});
      await wait(()=>host.waitForFunction(()=>window.fortressHostedRoom!==undefined || window.fortressSeatedResult!==undefined,null,{timeout:30000}));
      const roomCode=await wait(()=>host.evaluate(()=>window.fortressHostedRoom));
      if(typeof roomCode!=='string' || !roomCode) throw new Error('Hosted seat did not publish its room.');
      remote=await openSeat('remote',{room_code:roomCode});
      if(!rejection){
        seatWork=serviceSeats(host,remote,seatErrors,wait);
        // The viewer and the seats both run under the enclosing watchdog.
        seatWork.catch(stop);
      }
    }
    phase='navigation';
    await wait(()=>page.goto(process.argv[2]+'/index.html'));
    if(fault==='viewer-departure'){
      phase='departure';
      await wait(()=>page.waitForFunction(()=>window.fortressSpectatorDepartureReady===true || window.fortressSpectatorResult!==undefined,null,{timeout:45000}));
      const applicationFailed=await wait(()=>page.evaluate(()=>window.fortressSpectatorResult?.passed===false));
      if(!applicationFailed){
        if(host) await wait(()=>host.waitForFunction(()=>window.fortressHostAwaitingViewerDeparture===true,null,{timeout:15000}));
        departureClosed=await wait(()=>page.evaluate(()=>{
          const sockets=window.fortressSpectatorSockets;
          if(sockets.length!==1 || sockets[0].readyState!==1) return false;
          sockets[0].close(1000,'physical viewer departure'); return true;
        }));
        if(!departureClosed) throw new Error('no live viewer socket at buffered departure');
      }
    }
    phase='result';
    if(runtime.late_signal==='spectator_disconnected'){
      await wait(()=>page.waitForFunction(()=>window.fortressSpectatorDrainReady===true
        || window.fortressSpectatorResult!==undefined,null,{timeout:45000}));
      const ready=await wait(()=>page.evaluate(()=>window.fortressSpectatorDrainReady===true));
      if(!ready) throw new Error('Viewer did not reach the final SDK drain.');
      await wait(()=>host.evaluate(()=>{window.fortressHostDrainInject=true;}));
      await wait(()=>host.waitForFunction(()=>window.fortressHostDrainRejected===true || window.fortressSeatedResult!==undefined,null,{timeout:15000}));
      const rejected=await wait(()=>host.evaluate(()=>window.fortressHostDrainRejected===true));
      if(!rejected) throw new Error('Host did not reject the late spectator_disconnected signal.');
      await wait(()=>page.evaluate(()=>{window.fortressHostDrainRejected=true;}));
    }
    await wait(()=>page.waitForFunction(()=>window.fortressSpectatorResult!==undefined,null,{timeout:60000}));
    result=await wait(()=>page.evaluate(()=>window.fortressSpectatorResult));
    phase='state';
    state=await wait(()=>page.evaluate(()=>window.fortressSpectatorState));
    phase='socket-drain';
    await wait(()=>page.waitForFunction(()=>window.fortressSpectatorSockets.length===1
      && window.fortressSpectatorSockets[0].readyState===3,null,{timeout:5000}));
    viewerSocketClosed=true;
    if(runtime.late_signal){
      if(result?.passed!==false || result?.reason!=='browser final audit') throw new Error('Late SDK drain did not reject viewer completion.');
      await wait(()=>host.evaluate(()=>{window.fortressViewerDrainRejected=true;}));
    }
    if(seatWork){
      seats=await wait(()=>seatWork);
      for(const seat of [host,remote]){
        await wait(()=>seat.waitForFunction(()=>window.fortressSpectatorSockets.length===1
          && window.fortressSpectatorSockets[0].readyState===3,null,{timeout:5000}));
      }
      seats.socketsClosed=true;
    } else if(host){
      const outcome=seat=>wait(()=>seat.evaluate(()=>({
        open:window.fortressSpectatorSockets.length===1 && window.fortressSpectatorSockets[0].readyState===1,
        result:window.fortressSeatedResult
      })));
      const [h,r]=await Promise.all([outcome(host),outcome(remote)]);
      seats={hostLive:h.open && h.result===undefined,remoteLive:r.open && r.result===undefined};
      if(h.result || r.result) seats.unexpectedResult={host:h.result,remote:r.result};
    }
    if(seatErrors.host.length || seatErrors.remote.length) errors.push('seated browser errors',...seatErrors.host,...seatErrors.remote);
    phase='final';
    checkStopped();
    version=browser.version();
    await wait(()=>Promise.resolve());
    checkStopped();
    publish();
    if (errors.length || result.passed !== true) process.exitCode=1;
  } catch(error) {
    if(!stopState.forwarded) failures.push(error);
    process.exitCode=1;
    try {publish(phase);} catch(diagnosticError) {failures.push(diagnosticError);}
  } finally {
    stopState.active=false;
    clearTimeout(watchdog);
    tearingDown=true;
    try {await browser.close();} catch(cleanupError) {failures.push(cleanupError);}
    // Flush pending rejection handlers before retiring the owner.
    await new Promise(resolve=>setImmediate(resolve));
    stopState.retired=true;
  }
  if(failures.length)throw failures.length===1?failures[0]:new AggregateError(failures,'browser operation, reporting and cleanup failed');
}
async function serviceSeats(host,remote,errors,wait){
  let allowance=-1,confirmed=false,hostComplete=false;
  for(;;){
    const [h,r]=await Promise.all([
      wait(()=>host.evaluate(()=>({allowance:window.fortressRemoteAllowance??0,result:window.fortressSeatedResult}))),
      wait(()=>remote.evaluate(()=>({confirmed:window.fortressRemoteConfirmed===true,result:window.fortressSeatedResult})))
    ]);
    if(h.result?.passed===false || r.result?.passed===false || errors.host.length || errors.remote.length){
      throw new Error('Seated browser failed: '+JSON.stringify({host:h.result,remote:r.result,errors}));
    }
    if(h.result && r.result) return {host:h.result,remote:r.result};
    if(!r.result && h.allowance!==allowance){
      allowance=h.allowance;
      await wait(()=>remote.evaluate(value=>{window.fortressRemoteAllowance=value;},allowance));
    }
    if(r.confirmed && !confirmed && !h.result){
      confirmed=true;
      await wait(()=>host.evaluate(()=>{window.fortressRemoteConfirmed=true;}));
    }
    if(h.result && !hostComplete){
      hostComplete=true;
      await wait(()=>remote.evaluate(()=>{window.fortressHostComplete=true;}));
    }
    await wait(()=>new Promise(resolve=>setTimeout(resolve,20)));
  }
}
if (require.main===module) run().catch(reportFailure);
