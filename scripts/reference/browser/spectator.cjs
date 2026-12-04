// Run each exported participant in its own browser context.
const { inspect } = require('node:util');
const { performance: nodePerformance } = require('node:perf_hooks');
const fs = require('node:fs');
const { createHash } = require('node:crypto');
const REQUEST_FAILURE_LIMIT=32;
const REQUEST_TEXT_LIMIT=256;
const PHASES=new Set(['startup','navigation','departure','replacement-bootstrap','replacement','result','state','socket-drain',
  'final','lifecycle','restart-admission','restart-identity']);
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
  page.on('console', message => {if (message.type() === 'error' && !diagnostics?.expectedConsole?.(message)) errors.push(message.text());});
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
    for(const room of [runtime,runtime.restart].filter(Boolean)) {
      for(const name of ['viewer_token','host_token','key']) {
        if(typeof room[name]==='string' && room[name]) text=text.split(room[name]).join('[redacted]');
      }
    }
  } catch {}
  return text.replace(/\b(?:proxy-)?authorization["']?\s*[:=]\s*[^\r\n]*/gi,'Authorization: [redacted]')
    .replace(/\bBearer\s+[A-Za-z0-9._~+\/-]+=*/gi,'Bearer [redacted]');
}
function describeFailure(error) {
  try {
    const message=error instanceof Error ? error.message : inspect(error,{customInspect:false,getters:false,depth:2,maxStringLength:1024});
    return redact(message || 'Browser operation failed.').slice(0,1024);
  } catch {return 'Browser failure diagnostic unavailable.';}
}
class BrowserCloseFailure extends AggregateError {
  constructor(operations,closeFailure) {
    super([...operations,closeFailure.error],'browser operation and cleanup failed');
    this.operations=operations;
    this.closeFailure=closeFailure;
  }
}

function formatFailure(error,limit=null) {
  const diagnostic=redact(inspect(error,{customInspect:false,getters:false,depth:8,maxStringLength:limit}));
  return limit===null ? diagnostic : diagnostic.slice(0,limit);
}

function reportFailure(error) {
  process.exitCode=1;
  try {
    if(error instanceof BrowserCloseFailure) {
      const {error:closeError,exitBeforeClose}=error.closeFailure;
      const diagnostic={failure:describeFailure(closeError),exit_before_close:exitBeforeClose};
      try {diagnostic.detail=formatFailure(closeError,2048);} catch {}
      process.stderr.write('FORTRESS_SPECTATOR_CLOSE_ERROR '+JSON.stringify(diagnostic)+'\n');
      if(!error.operations.length) return;
      error=error.operations.length===1 ? error.operations[0] : new AggregateError(error.operations,'browser operations failed');
    }
    console.error(formatFailure(error));
  }
  catch {console.error('Browser probe failed; diagnostic unavailable.');}
}
function installViewerBridge(data) {
  window.fortressSpectatorRuntime=data;
  window.fortressSpectatorSockets=[];
  window.fortressCompletionPostCount=0;
  window.WebSocket=new Proxy(window.WebSocket,{construct(target,args,newTarget) {
    const socket=Reflect.construct(target,args,newTarget);
    window.fortressSpectatorSockets.push(socket);
    if(data.role==='departing' && !window.fortressSilentSocket){
      window.fortressSilentSocket={socket,released:false,earlyClose:false,closed:false};
      socket.addEventListener('close',()=>{
        const observed=window.fortressSilentSocket;
        observed.closed=true;
        observed.earlyClose=!observed.released;
      });
    }
    return socket;
  }});
  window.fortressSpectatorRequest=async(path,body,complete)=>{
    if(path==='/done' && body) window.fortressCompletionPostCount++;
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
      if(data.replacement && result.status===200){
        if(path==='/room' && body)window.fortressOriginalRoom=body;
        if(path==='/admit')window.fortressOriginalAdmission=body;
        if(path==='/accept')window.fortressOriginalAccept=body;
      }
    } catch {
      result={status:0};
    }
    complete(JSON.stringify(result));
  };
}
module.exports={installViewerBridge,observeErrors,run,reportFailure};
const readRuntime=()=>JSON.parse(fs.readFileSync(process.argv[3], 'utf8'));

async function run(failureSignal,registerGuard,runtime,write=output=>process.stdout.write(output)) {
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
  runtime ??= readRuntime();
  if(runtime.restart) return runLifecycle(runtime);
  const lifecycle=runtime.browser_fault==='lifecycle';
  const clock=()=>Math.round(nodePerformance.now()*1000);
  const launchStarted=clock();
  const browser = await chromium.launch({headless:true, executablePath:process.env.FORTRESS_CHROMIUM_EXECUTABLE,
    args:['--no-sandbox','--use-gl=angle','--use-angle=swiftshader','--enable-unsafe-swiftshader']});
  const opening=clock();
  const timingOutput=process.env.FORTRESS_SPECTATOR_TIMING_OUTPUT;
  const nowUs=()=>Number(process.hrtime.bigint()/1000n);
  const pageLifetimes=[];
  const newPage=context=>{
    if(timingOutput){
      context.on('page',page=>{
        const life=[nowUs()];
        pageLifetimes.push(life);
        page.once('close',()=>life.push(nowUs()));
      });
    }
    return context.newPage();
  };
  let gameplayStarted, viewerReady, closing, browserCloseUs, seatedReady=0, sessionSetupUs=0;
  let seats,replacement,tearingDown=false,phase='startup',result,state,departureClosed=false,viewerSocketClosed=false,published=false,version='unknown';
  let donePostCount,retainedWire,closeFailure;
  let viewerSocketWaitUs=0,seatedSocketWaitUs=null;
  const errors=[],requestFailures=[],seatedRequestFailures={host:[],remote:[],departing:[]},progress={},applicationFailures={};
  const membershipOutput=process.env.FORTRESS_SPECTATOR_MEMBERSHIP_OUTPUT;
  const membershipRows={host:0,remote:0};
  const observeProgress=(page,role)=>page.on('console', message=>{
    const label=message.text().match(/^FORTRESS_SPECTATOR_STAGE ([a-z][a-z_0-9]{0,52})$/);
    if(label) progress[role]=label[1];
    const failure=message.text().match(/^FORTRESS_SPECTATOR_FAILURE (.{1,256})$/);
    if(failure) applicationFailures[role]=failure[1];
    const membership=message.text().match(/^FORTRESS_SPECTATOR_MEMBERSHIP (.{1,1024})$/);
    if(membership && membershipOutput && membershipRows[role]<64){
      membershipRows[role]++;
      try {
        const observation=JSON.parse(membership[1]);
        if(!observation || typeof observation!=='object' || Array.isArray(observation)) throw new Error('Malformed membership observation.');
        fs.appendFileSync(membershipOutput,JSON.stringify({...observation,role})+'\n');
      } catch(error) {
        stop(new Error('Could not record seated membership trace.',{cause:error}));
      }
    }
  });
  const publish=(failedPhase,failure)=>{
    if(published) return;
    const report={browser:'Chromium',version,result,state,errors,requestFailures,departureClosed,viewerSocketClosed,seats};
    if(replacement) report.replacement=replacement;
    if(failedPhase){
      report.runnerFailurePhase=failedPhase;
      report.runnerFailureMessage=describeFailure(failure);
      report.stages=progress;
      report.applicationFailures=applicationFailures;
    }
    if(Object.values(seatedRequestFailures).some(rows=>rows.length)){
      report.seatedRequestFailures=Object.fromEntries(Object.entries(seatedRequestFailures).filter(([role,rows])=>role!=='departing' || rows.length));
    }
    if(runtime.late_signal || lifecycle || runtime.browser_fault?.startsWith('coordinated-drop')) report.donePostCount=donePostCount;
    const output=JSON.stringify(report,(_key,value)=>typeof value==='string'?redact(value):value);
    published=true;
    write(output);
  };
  const deadlineError=new Error('Spectator browser deadline exceeded.');
  let watchdog;
  const deadline=new Promise(resolve=>{watchdog=setTimeout(()=>{stop(deadlineError);resolve();},70000);});
  // The owner can stop between an awaited result and the next RPC.
  const wait=async(operation, recordFailure=error=>failures.push(error))=>{
    const pending=Promise.resolve().then(async()=>{
      checkStopped();
      try {return await operation();}
      catch(error){
        if(!stopState.retired){recordFailure(error);stopState.forwarded=true;}
        throw error;
      }
    });
    const value=await Promise.race(external?[pending,deadline,external]:[pending,deadline]);
    checkStopped();
    return value;
  };
  try {
    const context = await wait(()=>browser.newContext());
    const page = await wait(()=>newPage(context));
    observeErrors(page,errors,()=>tearingDown,{requestFailures,phase:()=>phase,
      expectedConsole:message=>phase==='replacement' && runtime.replacement==='host' && controlRejection(message,runtime.control+'/accept',403)});
    observeProgress(page,'viewer');
    const fault=runtime.browser_fault;
    const coordinatedDrop=['coordinated-drop','coordinated-drop-status-control'].includes(fault);
    const rejection=['initial-state','room-identity'].includes(fault);
    const hold=Number(process.env.FORTRESS_ACCEPT_DELAY_MS ?? 0);
    const acceptanceDelayMs=Number.isSafeInteger(hold) && hold>=1 && hold<=5000 ? hold : 0;
    const viewer={role:'viewer',endpoint:runtime.endpoint,control:runtime.control,viewer_token:runtime.viewer_token,
      browser_fault:fault,acceptanceDelayMs,replacement:runtime.replacement,late_signal:runtime.late_signal,
      stale_row:runtime.stale_row,wait_for_room_start:!!runtime.session};
    await wait(()=>page.addInitScript(installViewerBridge,viewer));
    let replacementPage;
    if(runtime.replacement){
      phase='replacement-bootstrap';
      replacementPage=await prepareReplacement({browser,runtime,wait,newPage,observeProgress,isTearingDown:()=>tearingDown});
    }
    let host,remote,departing,seatWork,roomCode;
    const seatErrors={host:[],remote:[],departing:[]};
    const openViewer=()=>page.goto(process.argv[2]+'/index.html');
    phase='navigation';
    if(runtime.session){
      const startupBudgetMs=30000;
      const startupExpires=clock()+startupBudgetMs*1000;
      const startupError=new Error('Spectator browser authentication deadline exceeded.');
      const beforeStartupExpiry=()=>{if(clock()>=startupExpires) throw startupError;};
      const waitForStartup=operation=>wait(()=>{
        beforeStartupExpiry();
        return operation();
      },stop);
      const seating={endpoint:runtime.endpoint,browser_fault:fault,session:runtime.session,
        replacement:runtime.replacement,late_signal:runtime.late_signal,trace_membership:!!membershipOutput};
      const openSeat=async(role,data)=>{
        const seatContext=await waitForStartup(()=>browser.newContext());
        const seat=await waitForStartup(()=>newPage(seatContext));
        observeErrors(seat,seatErrors[role],()=>tearingDown,{requestFailures:seatedRequestFailures[role],phase:()=>phase,
          expectedConsole:message=>phase==='replacement' && role==='host' && controlRejection(message,runtime.control+'/admit',400)});
        observeProgress(seat,role);
        await waitForStartup(()=>seat.addInitScript(installViewerBridge,{...seating,...data,role}));
        await waitForStartup(()=>seat.goto(process.argv[2]+'/index.html'));
        return seat;
      };
      const hostData={control:runtime.control,key:runtime.key,identity:runtime.identity,host_token:runtime.host_token,stale_row:runtime.stale_row};
      const authenticated=async(tab,resultKey)=>{
        await waitForStartup(()=>tab.waitForFunction(key=>window.fortressStartupAuthenticated===true || window[key]!==undefined,resultKey,{timeout:0}));
        return waitForStartup(()=>tab.evaluate(key=>window.fortressStartupAuthenticated===true && window[key]===undefined,resultKey));
      };
      const bootAndAuthenticate=async()=>{
        [host,remote,,departing]=await Promise.all([openSeat('host',hostData),openSeat('remote',{}),waitForStartup(openViewer),
          ...(coordinatedDrop?[openSeat('departing',{})]:[])]);
        if(departing && !await authenticated(departing,'fortressSeatedResult')) throw new Error('Departing seat unavailable for room handoff.');
        if(!await authenticated(remote,'fortressSeatedResult')) throw new Error('Remote seat unavailable for room handoff.');
        if(!await authenticated(page,'fortressSpectatorResult')) throw new Error('Viewer unavailable for room handoff.');
        if(!await authenticated(host,'fortressSeatedResult')) throw new Error('Host seat unavailable for room handoff.');
      };
      let startupWatchdog;
      const startupTimeout=new Promise(resolve=>{startupWatchdog=setTimeout(()=>{stop(startupError);resolve();},startupBudgetMs);});
      try {
        await Promise.race([bootAndAuthenticate(),startupTimeout]);
        checkStopped();
        beforeStartupExpiry();
      } finally {
        clearTimeout(startupWatchdog);
      }
      const releaseRoomStart=(tab,resultKey)=>wait(()=>tab.evaluate(key=>{
        if(window[key]!==undefined) return false;
        window.fortressRoomStart=true;
        return true;
      },resultKey));
      const waitingForRoom=clock();
      const hostReleased=await releaseRoomStart(host,'fortressSeatedResult');
      if(!hostReleased) throw new Error('Host seat unavailable for room handoff.');
      await wait(()=>host.waitForFunction(()=>window.fortressHostedRoom!==undefined || window.fortressSeatedResult!==undefined,null,{timeout:30000}));
      roomCode=await wait(()=>host.evaluate(()=>window.fortressSeatedResult===undefined ? window.fortressHostedRoom : undefined));
      sessionSetupUs=clock()-waitingForRoom;
      if(typeof roomCode!=='string' || !roomCode) throw new Error('Hosted seat did not publish its room.');
      for(const seat of departing?[remote,departing]:[remote]){
        const roomDelivered=await wait(()=>seat.evaluate(code=>{
          if(window.fortressSeatedResult!==undefined) return false;
          window.fortressSeatRoom=code;
          return true;
        },roomCode));
        if(!roomDelivered) throw new Error('Remote seat unavailable for room handoff.');
      }
      if(!await releaseRoomStart(page,'fortressSpectatorResult')) throw new Error('Viewer unavailable for room handoff.');
      if(!rejection){
        seatWork=serviceSeats(host,remote,seatErrors,wait,departing).then(outcome=>{
          seatedReady=clock();
          return outcome;
        });
        // The viewer and the seats both run under the enclosing watchdog.
        seatWork.catch(stop);
      }
    } else {
      await wait(openViewer);
    }
    gameplayStarted=clock();
    if(lifecycle || runtime.stale_row){
      phase='startup-offer';
      await exerciseStartupOffers(host,page,wait,lifecycle?4:1);
    }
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
    if(runtime.replacement){
      phase='replacement';
      replacement=await replaceParticipant({replacementPage,page,host,remote,roomCode,runtime,wait});
    }
    if(lifecycle){
      phase='lifecycle';
      retainedWire=await exerciseGap(host,remote,page,wait);
    }
    if(runtime.stale_row){
      phase='restart-admission';
      await wait(()=>page.waitForFunction(()=>window.fortressSpectatorAcceptAcknowledged===true
        || window.fortressSpectatorResult!==undefined,null,{timeout:30000}));
      if(!await wait(()=>page.evaluate(()=>window.fortressSpectatorAcceptAcknowledged===true))){
        throw Error('Fresh viewer did not acknowledge admission.');
      }
      phase='restart-identity';
      await wait(()=>page.waitForFunction(()=>window.fortressStaleRowRejected===true
        || window.fortressSpectatorResult!==undefined,null,{timeout:8000}));
      const rejected=await wait(()=>page.evaluate(()=>window.fortressStaleRowRejected===true && window.fortressSpectatorResult?.passed!==false));
      if(!rejected) throw Error('Fresh viewer did not confirm the prior-room row was discarded.');
      await wait(()=>host.evaluate(()=>{window.fortressStaleRowRejected=true;}));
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
    viewerReady=clock();
    if(runtime.late_signal || lifecycle || coordinatedDrop) donePostCount=await wait(()=>page.evaluate(()=>window.fortressCompletionPostCount));
    phase='state';
    state=await wait(()=>page.evaluate(()=>window.fortressSpectatorState));
    phase='socket-drain';
    const waitingViewer=clock();
    await wait(()=>page.waitForFunction(()=>window.fortressSpectatorSockets.length===1
      && window.fortressSpectatorSockets[0].readyState===3,null,{timeout:5000}));
    viewerSocketWaitUs=clock()-waitingViewer;
    viewerSocketClosed=true;
    if(runtime.late_signal){
      if(result?.passed!==false || result?.reason!=='browser final audit') throw new Error('Late SDK drain did not reject viewer completion.');
      await wait(()=>host.evaluate(()=>{window.fortressViewerDrainRejected=true;}));
    }
    if(lifecycle){
      if(result?.passed!==true) throw Error('Viewer did not verify the strict expiry boundary.');
      await wait(()=>host.evaluate(()=>{window.fortressGapViewerAudited=true;}));
    }
    if(fault==='coordinated-drop-status-control'){
      if(result?.passed!==false || result?.reason!=='coordinated drop status mismatch'){
        throw new Error('Viewer did not reject the status control: '+JSON.stringify(result));
      }
      await wait(()=>host.evaluate(()=>{window.fortressDropStatusRejected=true;}));
    }
    if(seatWork){
      seats=await wait(()=>seatWork);
      const waitingSeats=clock();
      for(const seat of [host,remote]){
        await wait(()=>seat.waitForFunction(()=>window.fortressSpectatorSockets.length===1
          && window.fortressSpectatorSockets[0].readyState===3,null,{timeout:5000}));
      }
      if(departing){
        await wait(()=>departing.waitForFunction(()=>{
          const observed=window.fortressSilentSocket;
          return window.fortressSpectatorSockets.length===1 && window.fortressSpectatorSockets[0]===observed.socket
            && observed.released && observed.closed && !observed.earlyClose && observed.socket.readyState===WebSocket.CLOSED;
        },null,{timeout:5000}));
        seats.silentSeatClosed=true;
      }
      seatedSocketWaitUs=clock()-waitingSeats;
      seats.socketsClosed=true;
      if(runtime.replacement==='viewer') {
        seats.host.replacement_confirmed=await wait(()=>host.evaluate(()=>window.fortressSeatedReplacementConfirmed));
      }
    } else if(host){
      const outcome=seat=>wait(()=>seat.evaluate(()=>({
        open:window.fortressSpectatorSockets.length===1 && window.fortressSpectatorSockets[0].readyState===1,
        result:window.fortressSeatedResult
      })));
      const [h,r]=await Promise.all([outcome(host),outcome(remote)]);
      seats={hostLive:h.open && h.result===undefined,remoteLive:r.open && r.result===undefined};
      if(h.result || r.result) seats.unexpectedResult={host:h.result,remote:r.result};
    }
    if(Object.values(seatErrors).some(rows=>rows.length)) errors.push('seated browser errors',...Object.values(seatErrors).flat());
    phase='final';
    if(runtime.late_signal || lifecycle || coordinatedDrop) donePostCount=await wait(()=>page.evaluate(()=>window.fortressCompletionPostCount));
    checkStopped();
    version=browser.version();
    await wait(()=>Promise.resolve());
    checkStopped();
    if (!result || typeof result.passed!=='boolean') throw Error('Malformed spectator page verdict.');
    if (errors.length || result.passed !== true) process.exitCode=1;
    publish();
  } catch(error) {
    if(!stopState.forwarded) failures.push(error);
    process.exitCode=1;
    try {publish(phase,error);} catch(diagnosticError) {failures.push(diagnosticError);}
  } finally {
    stopState.active=false;
    clearTimeout(watchdog);
    tearingDown=true;
    const exitBeforeClose=process.exitCode || 0;
    closing=clock();
    try {await browser.close();} catch(cleanupError) {
      closeFailure={error:cleanupError,exitBeforeClose};
    }
    browserCloseUs=clock()-closing;
    // Flush pending rejection handlers before retiring the owner.
    await new Promise(resolve=>setImmediate(resolve));
    stopState.retired=true;
  }

  if(closeFailure) throw new BrowserCloseFailure(failures,closeFailure);
  if(failures.length)throw failures.length===1?failures[0]:new AggregateError(failures,'browser operations failed');
  if(timingOutput){
    const teardownStarted=Math.max(viewerReady,seatedReady);
    const rooms=[{page_startup_us:gameplayStarted-opening-sessionSetupUs, session_setup_us:sessionSetupUs,
      gameplay_us:teardownStarted-gameplayStarted,teardown_us:closing-teardownStarted}];
    const browser={browser_launch_us:opening-launchStarted,browser_close_us:browserCloseUs,rooms};
    const socket_wait_us={viewer:viewerSocketWaitUs,seated:seatedSocketWaitUs};
    fs.appendFileSync(timingOutput,JSON.stringify({browser,socket_wait_us,page_lifetimes_us:pageLifetimes})+'\n');
  }
  return retainedWire;
}

async function exerciseStartupOffers(host,viewer,wait,count){
  const ready=await wait(()=>viewer.waitForFunction(expected=>window.fortressOfferHold===expected
    || window.fortressSpectatorResult, count, {timeout:15000}));
  if(await ready.jsonValue()!==true) throw Error('Viewer did not arm startup offer hold.');
  await wait(()=>host.evaluate(limit=>{window.fortressOfferLimit=limit;},count));
  if(count===1) return;
  const dropped=await wait(()=>viewer.waitForFunction(()=>window.fortressFirstAcceptDropped===true
    || window.fortressSpectatorResult, null, {timeout:8000}));
  if(await dropped.jsonValue()!==true){
    const failure=await wait(()=>viewer.evaluate(()=>{
      const {reason,held}=window.fortressSpectatorResult || {};
      return {reason,packets:held?.queued,bytes:held?.queued_bytes};
    }));
    throw Error('Viewer did not drop its first startup ACCEPT. '+JSON.stringify(failure));
  }
  await wait(()=>host.evaluate(limit=>{window.fortressOfferLimit=limit;},count+1));
}

async function exerciseGap(host,remote,viewer,wait){
  for(const frame of [0,1,2]){
    const holding=await wait(()=>viewer.waitForFunction(expected=>window.fortressHoldKeepaliveFrame===expected
      || window.fortressSpectatorResult,frame,{timeout:15000}));
    if(await holding.jsonValue()!==true) throw Error('Viewer did not reach keepalive probe boundary '+frame+'.');
    await wait(()=>host.evaluate(expected=>{window.fortressSendKeepaliveFrame=expected;},frame));
  }
  const gap=await wait(()=>viewer.waitForFunction(()=>window.fortressGapWaiting || window.fortressSpectatorResult,null,{timeout:30000}));
  if(await gap.jsonValue()!==true) throw Error('Viewer did not reach the authenticated tail gap.');
  const row=await wait(()=>host.evaluate(()=>window.fortressHeldTailRow));
  if(typeof row!=='string' || !/^[0-9a-f]{168}$/.test(row)) throw Error('Host did not retain the authenticated tail row.');
  const remoteId=await wait(()=>remote.evaluate(()=>window.fortressGapRemoteId));
  if(typeof remoteId!=='string' || !/^[0-9a-f-]{36}$/.test(remoteId)) throw Error('Remote seat identity unavailable at tail gap.');
  await wait(()=>viewer.evaluate(({row,remoteId})=>{window.fortressGapWire={row,remoteId};},{row,remoteId}));
  await wait(()=>remote.evaluate(value=>{window.fortressGapSendRow=value;},row));
  const foreign=await wait(()=>viewer.waitForFunction(()=>window.fortressForeignRejected || window.fortressSpectatorResult,null,{timeout:6000}));
  if(await foreign.jsonValue()!==true) throw Error('The real remote carrier did not leave liveness unchanged.');
  await wait(()=>host.evaluate(()=>{window.fortressReleaseTailRow=true;}));
  return row;
}

async function runLifecycle({restart,...initial}){
  const reports={};
  const collect=label=>output=>{reports[label]=JSON.parse(output);};
  let room='expired';
  try {
    const row=await run(undefined,undefined,initial,collect(room));
    if(reports.expired?.result?.passed!==true || !row) return;
    room='restarted';
    await run(undefined,undefined,{...restart,stale_row:row},collect(room));
  } catch(error) {
    reports[room] ??= {runnerFailurePhase:'startup',runnerFailureMessage:describeFailure(error)};
    throw error;
  } finally {
    process.stdout.write(JSON.stringify(reports));
  }
}
function controlRejection(message,url,status){
  const text='Failed to load resource: the server responded with a status of '+status;
  const reason={400:'Bad Request',403:'Forbidden',409:'Conflict'}[status];
  return message.location().url===url && (message.text()===text || message.text()===text+' ('+reason+')');
}
async function prepareReplacement({browser,runtime,wait,newPage,observeProgress,isTearingDown}){
  const role=runtime.replacement;
  const hostReplacement=role==='host';
  const context=await wait(()=>browser.newContext());
  const tab=await wait(()=>newPage(context));
  const errors=[];
  const path=hostReplacement?'/room':'/viewer';
  observeErrors(tab,errors,isTearingDown,{expectedConsole:message=>controlRejection(message,runtime.control+path,409)
    || (!hostReplacement && controlRejection(message,runtime.control+'/accept',403))});
  observeProgress(tab,'replacement');
  const credentials=hostReplacement?{host_token:runtime.host_token}:{viewer_token:runtime.viewer_token};
  await wait(()=>tab.addInitScript(installViewerBridge,{...credentials,role:'replacement',replacement:role,
    endpoint:runtime.endpoint,control:runtime.control}));
  await wait(()=>tab.goto(process.argv[2]+'/index.html'));
  await wait(()=>tab.waitForFunction(()=>window.fortressReplacementBooted===true,null,{timeout:30000}));
  if(errors.length)throw Error('replacement browser boot failed: '+JSON.stringify(errors));
  return {tab,errors,path};
}
async function replaceParticipant({replacementPage,page,host,remote,roomCode,runtime,wait}){
  const role=runtime.replacement;
  const hostReplacement=role==='host';
  const {tab,errors,path}=replacementPage;
  const original=await wait(()=>page.waitForFunction(()=>window.fortressReplacementState || window.fortressSpectatorResult,null,{timeout:45000}));
  const state=await wait(()=>original.jsonValue());
  if(!state?.row) throw Error('original viewer did not reach the terminal replacement barrier');
  const survivor=hostReplacement?page:host;
  const socketState=tab=>wait(()=>tab.evaluate(()=>window.fortressSpectatorSockets.map(socket=>socket.readyState)));
  const requireLive=async()=>{
    for(const tab of [survivor,remote]){
      const states=await socketState(tab);
      if(states.length!==1 || states[0]!==1) throw Error('original room survivor socket closed during replacement');
    }
  };
  if(!hostReplacement) await wait(()=>host.waitForFunction(()=>window.fortressHostReplacementReady===true,null,{timeout:10000}));
  await requireLive();
  const departing=hostReplacement?host:page;
  await wait(()=>departing.waitForFunction(()=>window.fortressSpectatorSockets.length===1
    && window.fortressSpectatorSockets[0].readyState===3,null,{timeout:5000}));
  const originalAccept=await wait(()=>page.evaluate(()=>window.fortressOriginalAccept));
  const originalRoom=await wait(()=>host.evaluate(()=>window.fortressOriginalRoom));
  const originalAdmission=await wait(()=>host.evaluate(()=>window.fortressOriginalAdmission));
  if(typeof originalAccept!=='string' || typeof originalRoom!=='string' || typeof originalAdmission!=='string'){
    throw Error('original replacement inputs missing');
  }
  const started=await wait(()=>tab.evaluate(input=>{
    if(window.fortressSpectatorSockets.length!==0 || window.fortressSeatedResult!==undefined)return false;
    window.fortressReplacementStart=input;
    return true;
  },{room_code:roomCode,row:state.row}));
  if(!started)throw Error('replacement SDK started or stopped before the original departure');
  const joinedHandle=await wait(()=>tab.waitForFunction(()=>window.fortressReplacementJoin || window.fortressSeatedResult,null,{timeout:15000}));
  const joined=await wait(()=>joinedHandle.jsonValue());
  const departedId=state[role];
  if(!joined?.uuid || joined.uuid===departedId || joined.room!==state.room || joined.code!==roomCode || joined.seated!==hostReplacement){
    throw Error('replacement did not join the same SDK room under a fresh identity: '+JSON.stringify(joined));
  }
  const request=(tab,path,body='')=>wait(()=>tab.evaluate(({path,body})=>new Promise(resolve=>{
    window.fortressSpectatorRequest(path,body,response=>resolve(JSON.parse(response)));
  }),{path,body}));
  const first=await request(tab,path,hostReplacement?originalRoom:JSON.stringify({viewer:joined.uuid}));
  if(first.status!==409 || first.body?.error!=='occupied') throw Error('replacement missed the original '+path+' fence');
  const admission=JSON.parse(originalAdmission);
  const attempted=await request(host,'/admit',JSON.stringify({...admission,[role]:joined.uuid}));
  if(attempted.status!==400 || attempted.body?.error!=='invalid_admission') throw Error('replacement acquired the original admission');
  const selected=await request(page,'/admission');
  if(selected.status!==200 || Object.keys(selected.body).length!==Object.keys(admission).length
    || Object.entries(admission).some(([key,value])=>selected.body[key]!==value)) {
    throw Error('replacement changed the selected admission');
  }
  const stale=await request(hostReplacement?page:tab,'/accept',originalAccept);
  if(stale.status!==403 || stale.body?.error!=='wrong_lifetime') throw Error('stale original ACCEPT reappeared after departure');
  if(hostReplacement){
    const take=await request(tab,'/take');
    if(take.status!==200 || Object.keys(take.body).length) throw Error('replacement host consumed a retired ACCEPT');
  }
  const sender=hostReplacement?joined.uuid:state.host;
  const transmitter=hostReplacement?tab:host;
  const receiver=hostReplacement?page:tab;
  await wait(()=>transmitter.evaluate(value=>{window.fortressSendReplacementRow=value;},hostReplacement?true:state.row));
  await wait(()=>receiver.waitForFunction(()=>window.fortressReplacementSender!==undefined,null,{timeout:5000}));
  const observed=await wait(()=>receiver.evaluate(()=>window.fortressReplacementSender));
  if(observed!==sender) throw Error('replacement replay did not arrive from the observed SDK sender');
  const auditPages=[page,hostReplacement?remote:host];
  for(const originalPage of auditPages){
    await wait(()=>originalPage.evaluate(uuid=>{window.fortressReplacementAudit=uuid;},joined.uuid));
  }
  for(const originalPage of auditPages){
    await wait(()=>originalPage.waitForFunction(()=>window.fortressReplacementAudited===true,null,{timeout:5000}));
  }
  await requireLive();
  const replacementSockets=await socketState(tab);
  if(replacementSockets.length!==1 || replacementSockets[0]!==1) throw Error('replacement socket closed before original state audits');
  await wait(()=>tab.evaluate(()=>{window.fortressReplacementComplete=true;}));
  await wait(()=>tab.waitForFunction(()=>window.fortressSeatedResult!==undefined,null,{timeout:5000}));
  const outcome=await wait(()=>tab.evaluate(()=>window.fortressSeatedResult));
  await wait(()=>tab.waitForFunction(()=>window.fortressSpectatorSockets.length===1
    && window.fortressSpectatorSockets[0].readyState===3,null,{timeout:5000}));
  if(outcome?.passed!==true || errors.length) throw Error('replacement SDK teardown failed: '+JSON.stringify({outcome,errors}));
  for(const originalPage of new Set([page,survivor,remote])){
    await wait(()=>originalPage.evaluate(()=>{window.fortressReplacementComplete=true;}));
  }
  return {role,original:{room:state.room,host:state.host,viewer:state.viewer},joined,survivorsLive:true,liveAudited:true,socketClosed:true,
    admission:{status:attempted.status,error:attempted.body.error,selected:{room:selected.body.room,host:selected.body.host,viewer:selected.body.viewer}},
    firstRejection:{path,status:first.status,error:first.body.error},
    replayedAccept:{status:stale.status,error:stale.body.error},...(hostReplacement?{takeEmpty:true}:{}),
    row:{frame:state.frame,sender:observed,sha256:createHash('sha256').update(Buffer.from(state.row,'hex')).digest('hex')}};
}
async function serviceSeats(host,remote,errors,wait,departing){
  let allowance=-1,confirmed=false,hostComplete=false,dropReleased=false;
  const state=tab=>wait(()=>tab.evaluate(()=>({
    allowance:window.fortressRemoteAllowance??0,
    confirmed:window.fortressRemoteConfirmed===true,
    ready:window.fortressDropReady===true,
    silent:window.fortressSilentSeat===true,
    earlyClose:window.fortressSilentSocket?.earlyClose,
    socketLive:window.fortressSpectatorSockets.length===1 && window.fortressSpectatorSockets[0]===window.fortressSilentSocket?.socket
      && window.fortressSilentSocket.socket.readyState===WebSocket.OPEN,
    result:window.fortressSeatedResult
  })));
  let silentSeatLive=false;
  for(;;){
    const [h,r,d]=await Promise.all([state(host),state(remote),departing?state(departing):null]);
    if(h.result?.passed===false || r.result?.passed===false || d?.result?.passed===false || Object.values(errors).some(rows=>rows.length)){
      throw new Error('Seated browser failed: '+JSON.stringify({host:h.result,remote:r.result,departing:d?.result,errors}));
    }
    if(d?.earlyClose) throw Error('Silent seat socket closed before release.');
    if(d?.silent && d.socketLive && r.confirmed) silentSeatLive=true;
    if(h.result && r.result && (!departing || d.result)){
      return {host:h.result,remote:r.result,...(departing?{departing:d.result,silentSeatLive}:{})};
    }
    if(!r.result && h.allowance!==allowance){
      allowance=h.allowance;
      for(const seat of departing && !dropReleased?[remote,departing]:[remote]){
        await wait(()=>seat.evaluate(value=>{window.fortressRemoteAllowance=value;},allowance));
      }
    }
    if(departing && h.ready && r.ready && d.ready && !dropReleased){
      dropReleased=true;
      for(const seat of [departing,remote,host]) await wait(()=>seat.evaluate(()=>{window.fortressDropGo=true;}));
    }
    if(r.confirmed && !confirmed && !h.result){
      confirmed=true;
      await wait(()=>host.evaluate(()=>{window.fortressRemoteConfirmed=true;}));
    }
    if(h.result && !hostComplete){
      hostComplete=true;
      if(departing){
        const released=await wait(()=>departing.evaluate(()=>{
          const observed=window.fortressSilentSocket;
          if(window.fortressSpectatorSockets.length!==1 || window.fortressSpectatorSockets[0]!==observed.socket
            || observed.earlyClose || observed.closed || observed.socket.readyState!==WebSocket.OPEN) return false;
          observed.released=true;
          window.fortressHostComplete=true;
          return true;
        }));
        if(!silentSeatLive || !released) throw Error('Silent seat socket did not survive to explicit release.');
      }
      await wait(()=>remote.evaluate(()=>{window.fortressHostComplete=true;}));
    }
    await wait(()=>new Promise(resolve=>setTimeout(resolve,20)));
  }
}
if (require.main===module) run().catch(reportFailure);
