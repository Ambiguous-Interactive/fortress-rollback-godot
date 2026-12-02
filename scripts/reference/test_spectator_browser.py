"""Value: reject exported qualification receipts without complete physical and canonical evidence."""
import copy
import io
import sys
from unittest import mock
import unittest
import subprocess
import shutil
import json
import os
import tempfile
import time
from copy import deepcopy
from pathlib import Path
from types import SimpleNamespace

from spectator_control import Control

from spectator_browser import validate, validate_fault, validate_departure, validate_host_departure, validate_replacement, validate_seats


class SpectatorBrowserExecutionDiagnosticsTests(unittest.TestCase):
    # Value: protects=room timings distinguish skipped socket polls from observed zero; fails_when=missing or invented seated observer wait is accepted;
    # why_new=accepted admission controls skip seat playback; seam=controller process receipt
    def test_successful_timing_reports_mark_skipped_seated_socket_polls(self):
        import spectator_browser

        phases = {phase: 0 for phase in ('page_startup_us', 'session_setup_us', 'gameplay_us', 'teardown_us')}
        browser = {'browser_launch_us': 0, 'browser_close_us': 0, 'rooms': [phases]}
        for fault, seated, accepted in ((None, 0, True), (None, None, False), ('initial-state', None, True), ('room-identity', 0, False)):
            with self.subTest(fault=fault, seated=seated), tempfile.TemporaryDirectory() as folder:
                output = Path(folder)

                def controller(_command, environment, _log, _timeout):
                    opened = time.monotonic_ns() // 1000
                    closed = opened + 1
                    timing = {'browser': browser, 'socket_wait_us': {'viewer': 0, 'seated': seated},
                              'page_lifetimes_us': [[opened, closed]] * 3}
                    Path(environment['FORTRESS_SPECTATOR_TIMING_OUTPUT']).write_text(json.dumps(timing) + '\n')
                    return 0, '{}', ''

                with (mock.patch.object(spectator_browser.owned_process, 'run_split', controller),
                      mock.patch.object(spectator_browser, 'validate_observer_output', return_value={})):
                    arguments = (output / 'runtime.json', 'http://local', {'FORTRESS_NODE_EXECUTABLE': 'node'}, output, None, fault)
                    if accepted:
                        result = spectator_browser._execute(*arguments)
                        self.assertEqual(result['phase_timings']['room_socket_wait_us'], [{'viewer': 0, 'seated': seated}])
                    else:
                        with self.assertRaisesRegex(ValueError, 'seated socket wait'):
                            spectator_browser._execute(*arguments)

    def test_execute_rejections_carry_bounded_browser_log_tail(self):
        import spectator_browser
        with tempfile.TemporaryDirectory() as folder:
            output = Path(folder)
            log = output / 'browser.log'
            runtime = output / 'runtime.json'
            url = 'http://127.0.0.1:12345'
            environment = {'PATH': '/bin'}
            control = object()
            cases = [
                ('{"errors":["browser request failed"]}', {}, r'browser.log tail.*request failed'),
                ('\n' * 4096 + 'net::ERR_ABORTED on /admission', {'fault': 'viewer-departure', 'acceptance_delay_ms': 1500},
                 'net::ERR_ABORTED on /admission'),
                ('viewer failure', {'fault': 'viewer-departure'}, 'viewer failure'),
                ('held response failure', {'acceptance_delay_ms': 1500}, 'held response failure'),
                (None, {}, r"exported spectator failed; browser.log tail: ''"),
            ]
            for content, options, diagnostic in cases:
                with self.subTest(options=options, has_log=content is not None):
                    if content is None:
                        log.unlink()
                    else:
                        log.write_text(content, encoding='utf-8')
                    args = (runtime, url, environment, output, control)
                    with mock.patch.object(spectator_browser, '_execute', side_effect=ValueError('exported spectator failed')) as execute:
                        with self.assertRaisesRegex(ValueError, diagnostic) as raised:
                            spectator_browser.execute(*args, **options)
                    execute.assert_called_once_with(*args, options.get('fault'), options.get('acceptance_delay_ms'))
                    self.assertLessEqual(len(str(raised.exception)), 2160)


class SpectatorBrowserTests(unittest.TestCase):
    def test_acceptance_delay_requires_a_scenario_that_reaches_acceptance(self):
        import signalfish_spectator_live as launcher
        for fault in [None, 'viewer-departure', 'host-departure', 'viewer-replacement', 'host-replacement', 'initial-state', 'room-identity']:
            with self.subTest(fault=fault), tempfile.TemporaryDirectory() as folder:
                arguments = ['spectator', '--godot', 'unused', '--server', 'unused', '--server-source', 'unused',
                             '--build-receipt', 'unused', '--output', folder, '--browser-viewer', '--acceptance-delay-ms', '1500']
                if fault is not None:
                    arguments += ['--browser-fault', fault]
                def publish_test_receipt(*_args, **_options):
                    (Path(folder) / 'spectator-live.json').write_text('{}')
                    return {}
                with (mock.patch.object(sys, 'argv', arguments), mock.patch.object(launcher, 'run', side_effect=publish_test_receipt) as run,
                      mock.patch.object(launcher, 'prepare_browser_downloads'), mock.patch('sys.stderr', io.StringIO())):
                    if fault in ['initial-state', 'room-identity']:
                        with self.assertRaisesRegex(SystemExit, '2'):
                            launcher.main()
                        run.assert_not_called()
                    else:
                        launcher.main()
                        run.assert_called_once()

    def test_replacement_receipt_binds_control_and_binary_evidence(self):
        ids = [format(role, '08x') + '-0000-0000-0000-000000000000' for role in range(4)]
        original = dict(zip(['room', 'host', 'viewer'], ids))
        for role in ['host', 'viewer']:
            with self.subTest(role=role):
                host = role == 'host'
                control = SimpleNamespace(admission=original, room={'code': 'original'}, viewer={'viewer': original['viewer']},
                                          received=1, rejected=3, accept=None, done={'complete': True})
                seats = {'remote': {'replacement_confirmed': 19, 'replacement_uuid': ids[3]}} if host else {'host': {'replacement_confirmed': 16}}
                observed = {'role': role, 'original': original,
                            'joined': {'room': ids[0], 'uuid': ids[3], 'code': 'original', 'seated': host},
                            'row': {'frame': 8, 'sender': ids[3] if host else ids[1], 'sha256': '03' * 32},
                            'survivorsLive': True, 'socketClosed': True, 'liveAudited': True,
                            **({'takeEmpty': True} if host else {}),
                            'firstRejection': {'path': '/room' if host else '/viewer', 'status': 409, 'error': 'occupied'},
                            'admission': {'status': 400, 'error': 'invalid_admission', 'selected': original},
                            'replayedAccept': {'status': 403, 'error': 'wrong_lifetime'}}
                good = {'replacement': observed, 'result': {'frame': 8}}
                validate_replacement(good, seats, control, role)
                for group, key, value in [('joined', 'uuid', original[role]), ('joined', 'room', 'foreign'),
                                          ('firstRejection', 'error', 'unauthorized'), ('replayedAccept', 'status', 200),
                                          ('admission', 'status', 200), ('admission', 'selected', {'host': ids[3]}),
                                          ('row', 'sender', original['viewer']), ('row', 'frame', 7), ('row', 'sha256', 'missing')]:
                    with self.subTest(observation=key):
                        changed = deepcopy(good)
                        changed['replacement'][group][key] = value
                        with self.assertRaises(ValueError):
                            validate_replacement(changed, seats, control, role)
                for key in ['survivorsLive', 'socketClosed', 'liveAudited']:
                    with self.subTest(observation=key):
                        changed = deepcopy(good)
                        changed['replacement'][key] = False
                        with self.assertRaises(ValueError):
                            validate_replacement(changed, seats, control, role)
                control.received = 2
                with self.assertRaisesRegex(ValueError, 'stale replacement control rejection'):
                    validate_replacement(good, seats, control, role)

    @unittest.skipUnless(shutil.which('node'), 'Node is required for acceptance process controls')
    # Value: real Node entrypoint rejects held-frame progress and completion before the application HTTP callback.
    def test_acceptance_process_observes_frame_progress_and_actual_acknowledgment(self):
        source = Path(__file__).parent / 'browser/spectator_acceptance.cjs'
        stub = """
const {EventEmitter}=require('node:events');
const fs=require('node:fs');
const failure={reason:'original acceptance operation failed',[require('node:util').inspect.custom](){
  fs.writeFileSync(process.env.FORTRESS_INSPECT_MARKER,'executed');throw Error('custom inspection replaced original failure');
}};
const page=new EventEmitter();
global.window={WebSocket:class {constructor(){this.readyState=1;}close(){this.readyState=3;}}};
page.addInitScript=async(fn,data)=>fn(data);
let route;
page.route=async(_pattern,callback)=>{route=callback;};
page.isClosed=()=>false;
let numericReads=0;
page.evaluate=async(fn,data)=>{
  const value=fn(data);
  if(Number.isSafeInteger(value)) {
    numericReads++;
    if(process.env.FORTRESS_TEST_ACCEPTANCE_MODE==='microtask-progress' && numericReads===2) {
      queueMicrotask(()=>{window.fortressSpectatorFrame=1;});
    }
  }
  return value;
};
page.waitForFunction=async fn=>{if(!fn())throw Error('fixture readiness failed');};
page.goto=async()=>{
  const mode=process.env.FORTRESS_TEST_ACCEPTANCE_MODE;
  window.fortressSpectatorFrame=0;
  window.fortressSpectatorAcceptAcknowledged=false;
  const socket=new window.WebSocket();
  const verdict=mode.startsWith('late-audit')?{passed:false,reason:'browser final audit',canonical_final:true}:{passed:true};
  const finish=()=>{
    if(mode==='early-departure')window.fortressSpectatorDepartureReady=true;
    if(mode==='early-success')window.fortressSpectatorResult={passed:true};
    if(mode==='late-audit-early-verdict')window.fortressSpectatorResult=verdict;
    window.fortressSpectatorAcceptAcknowledged=true;
    window.fortressSpectatorFrame=8;
    window.fortressSpectatorDepartureReady=true;
    window.fortressSpectatorResult=verdict;
    if(mode.startsWith('late-audit'))socket.close();
  };
  if(mode==='no-injection' || mode==='late-audit-no-hold'){finish();return;}
  await route({
    fetch:async()=>{if(mode==='held-progress')window.fortressSpectatorFrame=1;return {};},
    fulfill:async()=>{
      if(mode==='microtask-progress' && window.fortressSpectatorFrame!==1)throw Error('frame race injection did not run');
      finish();
      if(mode==='ack-progress-before-return')await new Promise(resolve=>setImmediate(resolve));
    }
  });
};
const browser={newContext:async()=>{
  if(process.env.FORTRESS_TEST_ACCEPTANCE_MODE==='malicious-inspect')throw failure;
  return {newPage:async()=>page};
},version:()=> 'stub',close:async()=>{}};
module.exports={chromium:{launch:async()=>browser}};
"""
        with tempfile.TemporaryDirectory() as folder:
            directory = Path(folder)
            package = directory / 'playwright.cjs'
            package.write_text(stub, encoding='utf-8')
            marker = directory / 'inspection-ran'
            runtime = directory / 'runtime.json'
            runtime.write_text(json.dumps({'browser_fault': 'viewer-departure'}), encoding='utf-8')
            for mode, expected_error in [('healthy', None), ('ack-progress-before-return', None),
                                         ('held-progress', 'playback advanced before acceptance acknowledgment'),
                                         ('microtask-progress', 'playback advanced before acceptance acknowledgment'),
                                         ('early-departure', 'playback completed before acceptance acknowledgment'),
                                         ('early-success', 'playback completed before acceptance acknowledgment'),
                                         ('late-audit', None),
                                         ('late-audit-no-hold', 'acceptance response hold was not observed'),
                                         ('late-audit-early-verdict', 'playback completed before acceptance acknowledgment'),
                                         ('no-injection', 'acceptance response hold was not observed'),
                                         ('malicious-inspect', 'original acceptance operation failed')]:
                order = directory / 'order.json'
                order.unlink(missing_ok=True)
                environment = {**os.environ, 'FORTRESS_PLAYWRIGHT_PACKAGE': str(package), 'FORTRESS_ACCEPT_DELAY_MS': '1',
                               'FORTRESS_TEST_ACCEPTANCE_MODE': mode, 'FORTRESS_INSPECT_MARKER': str(marker), 'FORTRESS_ORDER_OUTPUT': str(order)}
                result = subprocess.run(['node', str(source.resolve()), 'http://fixture.invalid', str(runtime)], env=environment,
                                        capture_output=True, encoding='utf-8', timeout=10)
                with self.subTest(mode=mode):
                    self.assertFalse(marker.exists(), 'custom inspection hook must not run')
                    self.assertEqual(result.returncode, 0 if expected_error is None and mode != 'late-audit' else 1)
                    if expected_error is None:
                        self.assertEqual(result.stderr, '')
                        self.assertEqual(json.loads(result.stdout)['errors'], [])
                        self.assertEqual(json.loads(order.read_text(encoding='utf-8'))['heldMs'], 1)
                    else:
                        self.assertIn(expected_error, result.stderr)

    @unittest.skipUnless(shutil.which('node'), 'Node is required for route ownership process controls')
    def test_acceptance_routes_remain_owned_and_redact_capabilities(self):
        directory = Path(__file__).parent / 'browser'
        stub = r"""
const fs=require('node:fs'),{EventEmitter}=require('node:events');
const phase=process.env.FORTRESS_ROUTE_PHASE;
const opaque=phase.endsWith('undefined');
const reason=opaque?undefined:Error('route-'+phase+'-safe\nAuthorization: Bearer REVIEW_SENTINEL\nruntime RUNTIME_CAPABILITY_SENTINEL');
const second=opaque && phase!=='undefined'?undefined:Error('second-route-safe');
const cleanup=opaque && phase!=='undefined'?undefined:Error('cleanup-safe\nAuthorization: Bearer REVIEW_SENTINEL');
const operation=Error('operation-safe');
const stats={closes:0,finished:false,closing:false,lateRPCs:[]};
const rpc=name=>{if(stats.closing)stats.lateRPCs.push(name);};
global.fixture={reason,second,cleanup,operation,stats};
global.window={WebSocket:class {}};
const page=new EventEmitter();
let handler,evaluations=0,fetches=0;
page.addInitScript=async(fn,data)=>{
  rpc('addInitScript');
  if(phase==='guard-init'){setTimeout(()=>global.rejectOwner(reason),0);await new Promise(resolve=>setTimeout(resolve,10));}
  return fn(data);
};
page.route=async(_pattern,callback)=>{rpc('route');handler=callback;};
page.isClosed=()=>false;
page.evaluate=async(fn,data)=>{
  rpc('evaluate');evaluations++;
  if(phase.startsWith('guard-audit') && evaluations===1){
    setTimeout(()=>global.rejectOwner(reason),0);await new Promise(resolve=>setTimeout(resolve,10));
    if(phase.includes('reject'))throw second;
  }
  if((phase==='evaluate' && evaluations===1) || (phase==='release' && evaluations===2))throw reason;
  return fn(data);
};
page.waitForFunction=()=>phase.startsWith('guard-audit')?Promise.resolve():new Promise(()=>{});
page.goto=async()=>{
  if(phase.startsWith('guard-audit')){window.fortressSpectatorResult={passed:true};return;}
  window.fortressSpectatorFrame=0;
  window.fortressSpectatorAcceptAcknowledged=false;
  const start=currentReason=>handler({fetch:async()=>{
    rpc('fetch');fetches++;
    if(phase==='guard-two' && fetches===1)throw reason;
    if(phase==='guard-two'){await new Promise(resolve=>setTimeout(resolve,10));return {};}
    if(phase.startsWith('late'))await new Promise(resolve=>setTimeout(resolve,phase==='late-after-close'?30:8));
    if(['fetch','undefined','late','late-after-close','late-multiple'].includes(phase))throw currentReason;
    return {};
  },fulfill:async()=>{rpc('fulfill');if(phase==='fulfill')throw reason;}});
  start(reason);
  if(phase==='late-multiple')start(second);
  if(phase==='guard-two')start(reason);
  if(phase.startsWith('late'))throw operation;
  return new Promise(()=>{});
};
const browser={newContext:async()=>({newPage:async()=>{
  rpc('newPage');
  if(phase.startsWith('guard-page')){
    setTimeout(()=>global.rejectOwner(reason),0);await new Promise(resolve=>setTimeout(resolve,10));
    if(phase.includes('reject'))throw second;
  }
  return page;
}}),version:()=> 'stub',close:async()=>{
  stats.closes++;stats.closing=true;
  await new Promise(resolve=>setTimeout(resolve,phase==='late-after-close'?2:phase.startsWith('guard-')?40:15));
  stats.finished=true;
  if(process.env.FORTRESS_ROUTE_CLOSE_FAILURE==='1')throw cleanup;
}};
module.exports={chromium:{launch:async()=>browser}};
"""
        script = """
const fs=require('node:fs'),path=require('node:path');
const directory=process.argv[1],runtime=process.argv[2],report=process.argv[3];
const runner=require(path.join(directory,'spectator.cjs')),run=runner.run;
runner.run=async(signal,registerGuard)=>{
  const auxiliary=new Promise((_resolve,reject)=>{global.rejectOwner=reject;});
  try {return await run(Promise.race([signal,auxiliary]),registerGuard);} catch(error) {
    const values=[];
    const visit=value=>{if(value instanceof AggregateError)value.errors.forEach(visit);else values.push(value);};
    visit(error);
    const fixture=global.fixture;
    fs.writeFileSync(report,JSON.stringify({route:values.includes(fixture.reason),cleanup:values.includes(fixture.cleanup),
      operation:values.includes(fixture.operation),second:values.includes(fixture.second),singleIdentity:error===fixture.reason,count:values.length,...fixture.stats}));
    throw error;
  }
};
process.argv=['node',path.join(directory,'spectator_acceptance.cjs'),'http://fixture.invalid',runtime];
require(path.join(directory,'spectator_acceptance.cjs'));
"""
        with tempfile.TemporaryDirectory() as folder:
            temporary = Path(folder)
            package = temporary / 'playwright.cjs'
            package.write_text(stub, encoding='utf-8')
            runtime = temporary / 'runtime.json'
            runtime.write_text(json.dumps({'viewer_token': 'RUNTIME_CAPABILITY_SENTINEL'}), encoding='utf-8')
            for phase in ['fetch', 'evaluate', 'release', 'fulfill', 'undefined', 'late', 'late-after-close', 'late-multiple',
                          'guard-two', 'guard-page', 'guard-init', 'guard-audit', 'guard-page-reject', 'guard-audit-reject',
                          'guard-page-reject-undefined', 'guard-audit-reject-undefined']:
                for close_failure in [False, True]:
                    report = temporary / (phase + str(close_failure) + '.json')
                    environment = {**os.environ, 'FORTRESS_PLAYWRIGHT_PACKAGE': str(package), 'FORTRESS_ACCEPT_DELAY_MS': '1',
                                   'FORTRESS_ROUTE_PHASE': phase, 'FORTRESS_ROUTE_CLOSE_FAILURE': str(int(close_failure))}
                    result = subprocess.run(['node', '--unhandled-rejections=strict', '-e', script, str(directory.resolve()), str(runtime), str(report)],
                                            env=environment, capture_output=True, encoding='utf-8', timeout=10)
                    with self.subTest(phase=phase, close_failure=close_failure):
                        self.assertEqual(result.returncode, 1)
                        self.assertTrue(report.exists(), 'the runner owner must receive the route failure')
                        observed = json.loads(report.read_text(encoding='utf-8'))
                        self.assertTrue(observed['route'], 'the original route reason must reach the owner unchanged')
                        opaque = phase.endswith('undefined') and phase != 'undefined'
                        if not opaque:
                            self.assertEqual(observed['cleanup'], close_failure)
                        self.assertEqual(observed['operation'], phase.startswith('late'))
                        if not opaque:
                            self.assertEqual(observed['second'], phase == 'late-multiple' or 'reject' in phase)
                        causes = 1 + int(phase.startswith('late')) + int(phase == 'late-multiple' or 'reject' in phase)
                        self.assertEqual(observed['count'], causes + int(close_failure), 'each independently rejected operation is retained once')
                        self.assertEqual(observed['closes'], 1)
                        self.assertTrue(observed['finished'])
                        self.assertEqual(observed['lateRPCs'], [], 'helper continuations must not start RPCs after owner stop')
                        if not close_failure and causes == 1:
                            self.assertTrue(observed['singleIdentity'])
                        self.assertIn('runnerFailurePhase', json.loads(result.stdout))
                        self.assertNotIn('REVIEW_SENTINEL', result.stdout + result.stderr)
                        self.assertNotIn('RUNTIME_CAPABILITY_SENTINEL', result.stdout + result.stderr)
                        self.assertNotIn('triggerUncaughtException', result.stderr)
                        self.assertIn('undefined' if phase.endswith('undefined') else 'route-' + phase + '-safe', result.stderr)

    @unittest.skipUnless(shutil.which('node'), 'Node is required for external failure process controls')
    def test_external_failure_prevents_ready_calls_publishing_success(self):
        source = Path(__file__).parent / 'browser/spectator.cjs'
        stub = """
const {EventEmitter}=require('node:events');
const page=new EventEmitter();
const rpc=name=>{global.trace.push(name);if(global.observedStop)global.lateRPCs.push(name);};
page.addInitScript=async()=>{rpc('addInitScript');};page.goto=async()=>{rpc('goto');};page.waitForFunction=async()=>{rpc('waitForFunction');};
let reads=0;
page.evaluate=async()=>{rpc('evaluate');return ++reads===1?{passed:true}:undefined;};
const browser={newContext:()=>{
  rpc('newContext');
  const pending=Promise.resolve({newPage:async()=>{rpc('newPage');return page;}});
  if(process.env.FORTRESS_EXTERNAL_PHASE.endsWith('context-gap'))pending.then(()=>queueMicrotask(()=>global.rejectExternal(global.originalReason)));
  return pending;
},
  version:()=>{
    if(process.env.FORTRESS_EXTERNAL_PHASE.endsWith('double-report'))queueMicrotask(()=>queueMicrotask(()=>global.rejectExternal(global.originalReason)));
    else if(process.env.FORTRESS_EXTERNAL_PHASE.endsWith('report'))global.rejectExternal(global.originalReason);
    return 'stub';
  },
  close:async()=>{global.closeCalls++;}};
module.exports={chromium:{launch:async()=>browser}};
"""
        script = """
const fs=require('node:fs'),source=process.argv[1],runtime=process.argv[2],report=process.argv[3];
global.originalReason=process.env.FORTRESS_EXTERNAL_PHASE.startsWith('undefined')?undefined:Error('external operation failed');global.closeCalls=0;
global.trace=[];global.lateRPCs=[];global.observedStop=false;
const signal=new Promise((_resolve,reject)=>{global.rejectExternal=reject;});
signal.catch(()=>{global.observedStop=true;global.trace.push('signal-observed');});
if(process.env.FORTRESS_EXTERNAL_PHASE.endsWith('ready'))global.rejectExternal(global.originalReason);
process.argv=['node',source,'http://fixture.invalid',runtime];
require(source).run(signal).catch(error=>{
  fs.writeFileSync(report,JSON.stringify({same:error===global.originalReason,closes:global.closeCalls,lateRPCs:global.lateRPCs,trace:global.trace}));process.exitCode=1;
});
"""
        with tempfile.TemporaryDirectory() as folder:
            temporary = Path(folder)
            package = temporary / 'playwright.cjs'
            package.write_text(stub, encoding='utf-8')
            runtime = temporary / 'runtime.json'
            runtime.write_text('{}', encoding='utf-8')
            for phase in ['ready', 'report', 'context-gap', 'double-report',
                          'undefined-ready', 'undefined-report', 'undefined-context-gap', 'undefined-double-report']:
                identity = temporary / (phase + '.json')
                result = subprocess.run(['node', '--unhandled-rejections=strict', '-e', script, str(source.resolve()), str(runtime), str(identity)],
                                        env={**os.environ, 'FORTRESS_PLAYWRIGHT_PACKAGE': str(package), 'FORTRESS_EXTERNAL_PHASE': phase},
                                        capture_output=True, encoding='utf-8', timeout=10)
                with self.subTest(phase=phase):
                    self.assertEqual(result.returncode, 1)
                    self.assertEqual(result.stderr, '')
                    observed = json.loads(identity.read_text(encoding='utf-8'))
                    self.assertTrue(observed['same'])
                    self.assertEqual(observed['closes'], 1)
                    self.assertEqual(observed['lateRPCs'], [], observed['trace'])
                    self.assertIn('runnerFailurePhase', json.loads(result.stdout))

    # Value: protects=participants authenticate before the room handoff; fails_when=host room is created before the remote or viewer can authenticate;
    # why_new=ordinary browser runs do not require remote startup delay; seam=Playwright double verifies the real controller's commands.
    @unittest.skipUnless(shutil.which('node'), 'Node is required for seated startup controls')
    def test_seated_room_handoff_waits_for_startup(self):
        source = Path(__file__).parent / 'browser/spectator.cjs'
        stub = """
const assert=require('node:assert/strict');
const {EventEmitter}=require('node:events');
const events=global.events;
const mode=process.env.SEAT_STARTUP_CASE;
let signalSiblingStarted,releaseSibling;
const siblingStarted=new Promise(resolve=>{signalSiblingStarted=resolve;});
class Page extends EventEmitter {
  window={};
  async addInitScript(_script,{role}) {
    this.role=role;
    if(mode==='host-rejected' && role==='remote'){
      signalSiblingStarted();
      await new Promise(resolve=>{releaseSibling=resolve;});
    }
  }
  async goto() {
    if(mode==='host-rejected'){
      if(this.role==='host'){
        await siblingStarted;
        throw new Error('host navigation rejected');
      }
      if(this.role==='remote') events.push('unexpected remote navigation');
    }
    if(this.role==='viewer'){
      events.push('viewer opened');
      if(mode==='navigation-stalls') await new Promise(()=>{});
    }
  }
  async waitForFunction(predicate,key) {
    if(this.role==='remote') {
      if(mode.startsWith('auth-')) global.startupNow=15000;
      Object.assign(this.window,mode==='remote-rejected'?{fortressSeatedResult:{passed:false}}:{fortressStartupAuthenticated:true});
      events.push('remote observed');
    } else if(this.role==='viewer'){
      if(!key) {
        assert.equal(this.window.fortressRoomStart,true);
        throw global.finished;
      }
      if(mode.startsWith('auth-')) global.startupNow=mode==='auth-late'?30000:29999;
      Object.assign(this.window,mode==='viewer-rejected'?{fortressSpectatorResult:{passed:false}}:{fortressStartupAuthenticated:true});
      events.push('viewer observed');
    } else if(key){
      if(mode==='auth-late') events.push('host polled after startup deadline');
      Object.assign(this.window,mode==='host-auth-rejected'?{fortressSeatedResult:{passed:false}}:{fortressStartupAuthenticated:true});
    } else {
      if(mode==='auth-near-edge') global.startupNow=44000;
      assert(events.includes('viewer observed'),'host room must wait for the authenticated viewer');
      assert.equal(this.window.fortressRoomStart,true);
      this.window.fortressHostedRoom='ABC123';
      if(mode==='host-terminal-with-room') this.window.fortressSeatedResult={passed:false};
      events.push('room published');
    }
    assert.equal(await this.evaluate(predicate,key),true);
  }
  async evaluate(action,...args) {
    global.window=this.window;
    const before=this.window.fortressRoomStart;
    if(this.role==='host' && !before && mode==='host-terminal-before-release') this.window.fortressSeatedResult={passed:false};
    if(this.role==='remote' && args[0]==='ABC123' && mode==='remote-terminal-before-room') this.window.fortressSeatedResult={passed:false};
    if(this.role==='viewer' && events.includes('room delivered') && mode==='viewer-terminal-before-room') this.window.fortressSpectatorResult={passed:false};
    try {
      const result=action(...args);
      if(!before && this.window.fortressRoomStart) events.push(this.role+' released');
      if(this.role==='remote' && args[0]==='ABC123' && this.window.fortressSeatRoom!==undefined) {
        assert.equal(this.window.fortressSeatRoom,'ABC123');
        events.push('room delivered');
      }
      return result;
    } finally {delete global.window;}
  }
}
const browser={newContext:async()=>({newPage:async()=>new Page()}),close:async()=>{
  if(releaseSibling){
    releaseSibling();
    await new Promise(resolve=>setImmediate(resolve));
  }
  events.push('closed');
}};
module.exports={chromium:{launch:async()=>browser}};
"""
        script = """
global.events=[];global.finished=new Error('viewer result wait reached');global.startupNow=0;
Object.defineProperty(require('node:perf_hooks').performance,'now',{value:()=>global.startupNow});
if(process.env.SEAT_STARTUP_CASE==='navigation-stalls'){
  const timer=global.setTimeout;
  global.setTimeout=(callback,ms,...args)=>timer(callback,ms===30000?5:ms,...args);
}
const source=process.argv[1];
process.argv=['node',source,'http://fixture.invalid','unused'];
require(source).run(undefined,undefined,{session:'seated',browser_fault:'initial-state'},()=>{}).catch(error=>{
  process.stdout.write(JSON.stringify({events,reason:error.message}));
  process.exitCode=1;
});
"""
        with tempfile.TemporaryDirectory() as folder:
            package = Path(folder) / 'playwright.cjs'
            package.write_text(stub, encoding='utf-8')
            booted = ['viewer opened']
            ready = [*booted, 'remote observed', 'viewer observed']
            room = [*ready, 'host released', 'room published']
            delivered = [*room, 'room delivered']
            for case, events, reason in (
                ('ready', [*delivered, 'viewer released'], 'viewer result wait reached'),
                ('auth-near-edge', [*delivered, 'viewer released'], 'viewer result wait reached'),
                ('auth-late', ready, 'Spectator browser authentication deadline exceeded.'),
                ('navigation-stalls', booted, 'Spectator browser authentication deadline exceeded.'),
                ('host-auth-rejected', ready, 'Host seat unavailable for room handoff.'),
                ('remote-rejected', [*booted, 'remote observed'], 'Remote seat unavailable for room handoff.'),
                ('viewer-rejected', ready, 'Viewer unavailable for room handoff.'),
                ('host-rejected', booted, 'host navigation rejected'),
                ('host-terminal-before-release', ready, 'Host seat unavailable for room handoff.'),
                ('host-terminal-with-room', room, 'Hosted seat did not publish its room.'),
                ('remote-terminal-before-room', room, 'Remote seat unavailable for room handoff.'),
                ('viewer-terminal-before-room', delivered, 'Viewer unavailable for room handoff.'),
            ):
                with self.subTest(case=case):
                    environment = {**os.environ, 'FORTRESS_PLAYWRIGHT_PACKAGE': str(package), 'SEAT_STARTUP_CASE': case}
                    result = subprocess.run(['node', '-e', script, str(source.resolve())], env=environment, capture_output=True, text=True, timeout=10)
                    self.assertEqual(result.returncode, 1)
                    self.assertEqual(result.stderr, '')
                    self.assertEqual(json.loads(result.stdout), {'events': [*events, 'closed'], 'reason': reason})

    @unittest.skipUnless(shutil.which('node'), 'Node is required for browser process controls')
    def test_runner_process_rejects_active_request_failure(self):
        source = Path(__file__).parent / 'browser/spectator.cjs'
        scratch = Path(__file__).resolve().parents[2] / '.cache/scratch'
        scratch.mkdir(parents=True, exist_ok=True)
        stub = """
const {EventEmitter}=require('node:events');
const page=new EventEmitter();
page.addInitScript=async()=>{};
page.goto=async()=>{if(process.env.FORTRESS_TEST_REQUEST_FAILURE==='1')page.emit('requestfailed',{});};
page.waitForFunction=async()=>{};
let reads=0;
page.evaluate=async()=>++reads===1?{passed:true}:undefined;
const browser={newContext:async()=>({newPage:async()=>page}),version:()=> 'stub',close:async()=>page.emit('requestfailed',{})};
module.exports={chromium:{launch:async()=>browser}};
"""
        with tempfile.TemporaryDirectory(prefix='spectator-request-', dir=scratch) as folder:
            directory = Path(folder)
            package = directory / 'playwright.cjs'
            package.write_text(stub, encoding='utf-8')
            runtime = directory / 'runtime.json'
            runtime.write_text('{}', encoding='utf-8')
            for failure in [False, True]:
                environment = {**os.environ, 'FORTRESS_PLAYWRIGHT_PACKAGE': str(package), 'FORTRESS_TEST_REQUEST_FAILURE': '1' if failure else '0'}
                result = subprocess.run(['node', str(source.resolve()), 'http://fixture.invalid', str(runtime)], env=environment,
                                        capture_output=True, encoding='utf-8', timeout=10)
                with self.subTest(failure=failure):
                    self.assertEqual(result.stderr, '')
                    self.assertEqual(result.returncode, 1 if failure else 0)
                    report = json.loads(result.stdout)
                    self.assertIs(report['result']['passed'], True)
                    self.assertEqual(report['errors'], ['browser request failed'] if failure else [])

    @unittest.skipUnless(shutil.which('node'), 'Node is required for browser event controls')
    def test_request_failures_are_fatal_until_deliberate_teardown(self):
        source = Path(__file__).parent / 'browser/spectator.cjs'
        script = """
const assert=require('node:assert/strict');
const {EventEmitter}=require('node:events');
const {observeErrors}=require(process.argv[1]);
const page=new EventEmitter(), errors=[];
let closing=false;
observeErrors(page,errors,()=>closing);
page.emit('pageerror',new Error('page failure'));
page.emit('console',{type:()=> 'log',text:()=> 'ignored'});
page.emit('console',{type:()=> 'error',text:()=> 'console failure'});
assert.deepEqual(errors,['page failure','console failure']);
page.emit('requestfailed',{});
assert.equal(errors.length,3,'active request failure must be captured');
closing=true;
page.emit('requestfailed',{});
assert.equal(errors.length,3,'deliberate close must not invent a request failure');
"""
        result = subprocess.run(['node', '-e', script, str(source.resolve())], capture_output=True, encoding='utf-8', timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_fault_requires_no_acceptance_completion_or_playback(self):
        browser = {'browser': 'Chromium', 'version': '156.0', 'errors': [],
                   'result': {'passed': False, 'reason': 'browser initial-state binding', 'errors': []},
                   'state': {'compared': 0, 'frame': 0, 'simulations': 0, 'accept_pending': False, 'accept_delivered': False}}
        control = Control()
        validate_fault(1, browser, True, control, 'initial-state')
        with self.assertRaisesRegex(ValueError, 'intended rejection'):
            validate_fault(1, browser, True, control, 'room-identity')
        wrong_cause = {**browser, 'result': {**browser['result'], 'reason': 'browser admission metadata binding'}}
        with self.assertRaisesRegex(ValueError, 'intended rejection'):
            validate_fault(1, wrong_cause, True, control, 'initial-state')
        with self.assertRaises(ValueError):
            validate_fault(1, browser, True, control, 'initial-state', 'late browser teardown failure')
        for changes in [{'accepted_once': True}, {'received': 1}, {'done': {}}, {'done': {'complete': True}}]:
            with self.subTest(control=changes), self.assertRaises(ValueError):
                mutated = Control()
                for key, value in changes.items():
                    setattr(mutated, key, value)
                validate_fault(1, browser, True, mutated, 'initial-state')
        for field, value in browser['state'].items():
            for bad in [None, True if type(value) is int else 1, 1 if type(value) is int else True, float(value)]:
                with self.subTest(field=field, value=bad), self.assertRaises(ValueError):
                    validate_fault(1, {**browser, 'state': {**browser['state'], field: bad}}, True, control, 'initial-state')
        for changes in [{'state': None}, {'state': {}}, {'errors': ['late failure']}, {'result': {}}]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                validate_fault(1, {**browser, **changes}, True, control, 'initial-state')
        for code, alive in [(0, True), (1, False)]:
            with self.subTest(code=code, alive=alive), self.assertRaises(ValueError):
                validate_fault(code, browser, alive, control, 'initial-state')

    def healthy(self):
        host = {'passed': True, 'frames': 48, 'seated_players': 2, 'confirmed': 47, 'host_rollbacks': 46}
        browser = {'browser': 'Chromium', 'version': '156.0', 'errors': [], 'result':
                   {'passed': True, 'frames': 48, 'compared': 48, 'viewer_seated': False, 'paused_turns': 12,
                    'paused_rows': 8, 'viewer_binary_receives': 51, 'catchup_steps': 4}}
        return host, browser

    def test_paired_seats_require_verified_rows_admitted_traffic_and_distinct_slots(self):
        for fault, frames in [(None, 48), ('host-departure', 20)]:
            result = {'passed': True, 'frames': frames, 'confirmed': frames - 1,
                      'seated_players': 2, 'seated_rows': frames, 'seated_relay_receives': frames + 5}
            seats = {'host': {**result, 'slot': 1, 'exact_first_row_retry': True, 'exact_first_seated_retry': True}, 'remote': {**result, 'slot': 0}, 'socketsClosed': True}
            validate_seats(seats, fault)
            for role in ['host', 'remote']:
                for field, bad in [('seated_rows', None), ('seated_rows', frames - 1), ('seated_relay_receives', 0),
                                   ('seated_relay_receives', True), ('slot', True), ('slot', 2), ('confirmed', frames)]:
                    candidate = deepcopy(seats)
                    candidate[role][field] = bad
                    with self.subTest(role=role, field=field, bad=bad), self.assertRaises(ValueError):
                        validate_seats(candidate, fault)
            with self.assertRaisesRegex(ValueError, 'distinct agreed slots'):
                validate_seats({**seats, 'remote': seats['host']}, fault)
            for evidence in [None, 1, False]:
                for retry in ['exact_first_row_retry', 'exact_first_seated_retry']:
                    with self.assertRaisesRegex(ValueError, 'exact spectator or seated retry'):
                        validate_seats({**seats, 'host': {**seats['host'], retry: evidence}}, fault)
                with self.assertRaisesRegex(ValueError, 'socket teardown'):
                    validate_seats({**seats, 'socketsClosed': evidence}, fault)

    def test_each_required_observation_rejects_absence_and_numeric_lookalikes(self):
        host, browser = self.healthy()
        validate(host, browser)
        for section in ['host', 'result']:
            row = host if section == 'host' else browser['result']
            for field, value in row.items():
                for bad in [None, 1 if type(value) is bool else True, float(value), 0]:
                    if type(bad) is type(value) and bad == value:
                        continue
                    first, second = copy.deepcopy((host, browser))
                    target = first if section == 'host' else second['result']
                    target[field] = bad
                    with self.subTest(section=section, field=field, value=bad), self.assertRaises(ValueError):
                        validate(first, second)
        for changes in [{'browser': 'Firefox'}, {'version': ''}, {'errors': ['late engine failure']}, {'result': None}]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                validate(host, {**browser, **changes})
        for changes in [{'catchup_steps': 5}, {'catchup_steps': 1}, {'paused_rows': 1}]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                validate(host, {**browser, 'result': {**browser['result'], **changes}})
        for first, second in [(None, browser), (host, None), ({}, {}), (host, {'result': []})]:
            with self.subTest(first=first, second=second), self.assertRaises(ValueError):
                validate(first, second)


    # Value: require exact late SDK rejection, canonical history, and no successful completion acknowledgment.
    def test_late_sdk_control_requires_the_exact_signal_and_closed_room(self):
        from spectator_browser import LATE_SIGNALS, validate_late_failure
        for signal in LATE_SIGNALS:
            host, browser = self.healthy()
            seat = {'passed': True, 'frames': 48, 'confirmed': 47, 'seated_players': 2, 'seated_rows': 48, 'seated_relay_receives': 39}
            host.update(seat, slot=0, exact_first_row_retry=True, exact_first_seated_retry=True,
                        late_viewer_disconnection=True, late_viewer_departure_frame=48, selected_host='host', selected_viewer='viewer')
            browser.update(viewerSocketClosed=True, requestFailures=[], donePostCount=0,
                           seats={'host': host, 'remote': {**seat, 'slot': 1}, 'socketsClosed': True})
            browser['result'].update(passed=False, reason='browser final audit', canonical_final=True, socket_live_at_rejection=True,
                                     relay_code=2 if signal == 'spectator_left' else 0, errors=[] if signal == 'spectator_disconnected' else [signal],
                                     selected_host='host', selected_viewer='viewer')
            control = SimpleNamespace(accepted_once=True, received=1, done=None)
            verdict = validate_late_failure(1, browser, control, signal, '')
            self.assertEqual((verdict['rejected'], verdict['browser_exit_code']), (True, 1))
            for code, stderr in [(0, ''), (1, 'browser cleanup failed')]:
                with self.subTest(signal=signal, code=code, stderr=stderr), self.assertRaises(ValueError):
                    validate_late_failure(code, browser, control, signal, stderr)
            for controls in [{'accepted_once': False}, {'received': True}, {'done': {'complete': True}}]:
                bad = SimpleNamespace(**{**vars(control), **controls})
                with self.subTest(signal=signal, controls=controls), self.assertRaises(ValueError):
                    validate_late_failure(1, browser, bad, signal, '')
            for key, value in {'reason': 'browser playback step', 'errors': ['unrelated'], 'canonical_final': 1, 'socket_live_at_rejection': False}.items():
                changed = {**browser, 'result': {**browser['result'], key: value}}
                with self.subTest(signal=signal, key=key), self.assertRaises(ValueError):
                    validate_late_failure(1, changed, control, signal, '')
            for changes in [{'viewerSocketClosed': False}, {'runnerFailurePhase': 'final'}, {'requestFailures': ['unrelated']}]:
                with self.subTest(signal=signal, changes=changes), self.assertRaises(ValueError):
                    validate_late_failure(1, {**browser, **changes}, control, signal, '')
            for count in [None, False, 1]:
                with self.subTest(signal=signal, count=count), self.assertRaisesRegex(ValueError, 'attempted a completion POST'):
                    validate_late_failure(1, {**browser, 'donePostCount': count}, control, signal, '')
            replacement = {**browser, 'result': {**browser['result'], 'selected_viewer': 'another-viewer'}}
            with self.assertRaisesRegex(ValueError, 'selected host or viewer identity'):
                validate_late_failure(1, replacement, control, signal, '')
            host['late_viewer_disconnection'] = False
            if signal == 'spectator_disconnected':
                with self.assertRaisesRegex(ValueError, 'did not stop host publication'):
                    validate_late_failure(1, browser, control, signal, '')

    def test_departure_requires_physical_pause_and_host_continuation(self):
        host = {'passed': True, 'frames': 48, 'seated_players': 2, 'confirmed': 47, 'host_rollbacks': 46,
                'viewer_departure_observed': True, 'publication_stopped': True, 'host_frame_at_departure': 20, 'host_resumed_frame': 20}
        browser = {'browser': 'Chromium', 'version': '156.0', 'errors': [], 'departureClosed': True, 'result': {
            'passed': True, 'departure': 'viewer', 'socket_departed': True, 'playback_stopped': True, 'viewer_seated': False,
            'frame': 8, 'compared': 8, 'buffered_rows': 3, 'simulations_before': 8, 'simulations_after': 8}}
        validate_departure(host, browser)
        for section in ['host', 'result']:
            row = host if section == 'host' else browser['result']
            for field, value in row.items():
                alternatives = [None, float(value), True] if type(value) is int else [None, False if value is True else True]
                for bad in alternatives:
                    first, second = copy.deepcopy((host, browser))
                    target = first if section == 'host' else second['result']
                    target[field] = bad
                    with self.subTest(section=section, field=field, bad=bad), self.assertRaises(ValueError):
                        validate_departure(first, second)
        for field in ['host_frame_at_departure', 'host_resumed_frame']:
            with self.assertRaisesRegex(ValueError, field):
                validate_departure({**host, field: 19}, browser)
        for changes in [{'frame': 20}, {'compared': 7}, {'buffered_rows': 1}, {'simulations_after': 9}]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                validate_departure(host, {**browser, 'result': {**browser['result'], **changes}})
        for changes in [{'departureClosed': False}, {'errors': ['late failure']}]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                validate_departure(host, {**browser, **changes})

    def test_host_departure_requires_remote_event_before_any_poll(self):
        host = {'passed': True, 'departure': 'host', 'frames': 20, 'confirmed': 19, 'host_rollbacks': 18,
                'socket_closed': True, 'remote_host_departure_observed': True, 'publication_stopped': True, 'viewer_paused_frame': 8}
        browser = {'browser': 'Chromium', 'version': '156.0', 'errors': [], 'departureClosed': False, 'result': {
            'passed': True, 'departure': 'host', 'socket_departed': False, 'playback_stopped': True, 'viewer_seated': False,
            'selected_host_departed': True, 'viewer_binary_receives': 15, 'frame': 8, 'compared': 8,
            'buffered_rows': 3, 'simulations_before': 8, 'simulations_after': 8}}
        validate_host_departure(host, browser)
        for section, row in [('host', host), ('result', browser['result'])]:
            for field, value in row.items():
                for bad in [None, True if type(value) is int else 1, float(value) if type(value) is int else 'foreign']:
                    first, second = copy.deepcopy((host, browser))
                    (first if section == 'host' else second['result'])[field] = bad
                    with self.subTest(section=section, field=field, bad=bad), self.assertRaises(ValueError):
                        validate_host_departure(first, second)
        for changes in [{'selected_host_departed': False}, {'frame': 20}, {'compared': 7}, {'buffered_rows': 1},
                        {'simulations_after': 9}, {'socket_departed': True}, {'viewer_binary_receives': 0}]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                validate_host_departure(host, {**browser, 'result': {**browser['result'], **changes}})
        for changes in [{'departureClosed': True}, {'errors': ['late failure']}]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                validate_host_departure(host, {**browser, **changes})


class SpectatorDisposalAbortTests(unittest.TestCase):
    # Value: protects=only the exact result-paired /done and /viewer disposal aborts are acknowledged;
    # fails_when=a real request failure or a page that died mid-run is classified as expected;
    # why_new=the pinned web transport reports the page's own completed control POST as
    # net::ERR_ABORTED during result-phase bookkeeping, demonstrated beside a passing result
    # (#322) and beside an intended admission rejection; seam=spectator_browser
    CONTROL = 'http://127.0.0.1:42855'
    ARTIFACT = {'origin': CONTROL, 'path': '/done', 'method': 'POST', 'resourceType': 'fetch',
                'failure': 'net::ERR_ABORTED', 'phase': 'result'}
    PASSED = {'passed': True, 'departure': 'host', 'socket_departed': False, 'selected_host_departed': True,
              'playback_stopped': True, 'viewer_seated': False, 'frame': 8, 'compared': 8, 'buffered_rows': 3,
              'simulations_before': 8, 'simulations_after': 8, 'viewer_binary_receives': 15}
    HOST = {'passed': True, 'departure': 'host', 'frames': 20, 'confirmed': 19, 'host_rollbacks': 18,
            'socket_closed': True, 'remote_host_departure_observed': True, 'publication_stopped': True,
            'viewer_paused_frame': 8}
    REJECTED = {'passed': False, 'reason': 'browser initial-state binding', 'errors': []}
    STATE = {'accept_delivered': False, 'accept_pending': False, 'compared': 0, 'frame': 0, 'simulations': 0}

    def control(self):
        return SimpleNamespace(allowed_origin='http://127.0.0.1:42856', origin=self.CONTROL,
                               accepted_once=False, received=0, done=None)

    def test_disposal_identifies_the_control_destination(self):
        from spectator_browser import classify_browser_output
        control = Control(allowed_origin='http://127.0.0.1:42856')
        self.addCleanup(control.server.server_close)
        for origin, accepted in [(control.origin, True), (control.allowed_origin, False)]:
            request = {**self.ARTIFACT, 'origin': origin}
            _, failure = classify_browser_output(1, '', json.dumps(self.browser(requestFailures=[request])), control)
            self.assertEqual(failure is None, accepted)

    def browser(self, **changes):
        # A deep copy keeps a nested mutation in one report from leaking into
        # the class-level fixtures another case reads.
        report = {'browser': 'Chromium', 'version': '156.0', 'errors': ['browser request failed'],
                  'requestFailures': [dict(self.ARTIFACT)], 'departureClosed': False, 'result': deepcopy(self.PASSED)}
        report.update(changes)
        return report

    def test_exact_artifact_is_acknowledged_and_retained_as_evidence(self):
        from spectator_browser import acknowledge_disposal_abort, classify_browser_output
        report = self.browser()
        classified, failure = classify_browser_output(1, '', json.dumps(report), self.control())
        self.assertIsNone(failure, 'the acknowledged disposal abort does not reject exit code 1')
        self.assertEqual(classified['errors'], [], 'the acknowledged abort must not fail the gate')
        self.assertEqual(classified['requestFailures'], [], 'the acknowledged abort moves out of the fatal list')
        self.assertEqual(classified['acknowledged_disposal_abort'], self.ARTIFACT, 'the observation stays visible in the receipt')
        validate_host_departure(self.HOST, classified)
        healthy, failure = classify_browser_output(0, '', json.dumps({'browser': 'Chromium', 'errors': [], 'result': self.PASSED}), self.control())
        self.assertIsNone(failure, 'healthy exit stays accepted')
        self.assertNotIn('acknowledged_disposal_abort', healthy, 'healthy reports gain no acknowledgment')

    def test_execution_path_rejections(self):
        from spectator_browser import classify_browser_output
        failure = 'exported spectator failed; inspect browser.log'
        self.assertEqual(classify_browser_output(1, 'node printed an error', '{"errors":[]}', self.control()), (None, failure), 'stderr stays fatal')
        self.assertEqual(classify_browser_output(1, '', 'not json', self.control()), (None, failure), 'malformed output stays fatal')
        for returncode in [1, 3]:
            report = self.browser()
            report['result'].update(passed=False, reason='browser playback step')
            classified, rejection = classify_browser_output(returncode, '', json.dumps(report), self.control())
            self.assertEqual(rejection, failure, f'exit {returncode} without acknowledgment stays rejected')
            self.assertEqual(classified['errors'], ['browser request failed'], f'exit {returncode} keeps its error')

    def test_prepopulated_acknowledgment_cannot_authorize_a_nonzero_exit(self):
        from spectator_browser import classify_browser_output
        forged = self.browser(errors=[], requestFailures=[], acknowledged_disposal_abort={})
        for code in (1, 2, -9):
            with self.subTest(code=code):
                report, failure = classify_browser_output(code, '', json.dumps(forged), self.control())
                self.assertIsNotNone(failure)
                self.assertNotIn('acknowledged_disposal_abort', report)
        for code in (2, -9):
            _, failure = classify_browser_output(code, '', json.dumps(self.browser()), self.control())
            self.assertIsNotNone(failure, 'the exact artifact can only account for exit code 1')

    def test_mutations_stay_fatal(self):
        from spectator_browser import acknowledge_disposal_abort, classify_browser_output
        mutations = [
            ('second failure', lambda report: report['requestFailures'].append(
                {**self.ARTIFACT, 'path': '/admission', 'phase': 'state'})),
            ('page failed mid-run', lambda report: report['result'].update(passed=False, reason='browser playback step')),
            ('different failure code', lambda report: report['requestFailures'][0].update(failure='net::ERR_CONNECTION_REFUSED')),
            ('different phase', lambda report: report['requestFailures'][0].update(phase='departure')),
            ('different path', lambda report: report['requestFailures'][0].update(path='/admission')),
            ('wrong origin', lambda report: report['requestFailures'][0].update(origin='http://127.0.0.1:1')),
            ('foreign error text', lambda report: report.update(errors=['browser console error'])),
            ('no failures at all', lambda report: report.update(requestFailures=[])),
            ('runner failure phase', lambda report: report.update(runnerFailurePhase='final')),
        ]
        for name, mutate in mutations:
            with self.subTest(name=name):
                report = self.browser()
                mutate(report)
                classified, rejection = classify_browser_output(1, '', json.dumps(report), self.control())
                self.assertEqual(rejection, 'exported spectator failed; inspect browser.log', name + ' must stay fatal')
                self.assertNotIn('acknowledged_disposal_abort', classified, name + ' stays unacknowledged')
                self.assertTrue(classified['errors'], name + ' keeps its fatal error')
                with self.assertRaises(ValueError, msg=name + ' fails the departure gate'):
                    validate_host_departure(self.HOST, classified)

    def test_rejection_paired_viewer_abort_is_acknowledged(self):
        from spectator_browser import acknowledge_disposal_abort, validate_fault
        artifact = {**self.ARTIFACT, 'path': '/viewer'}
        report = self.browser(**{'requestFailures': [artifact], 'result': dict(self.REJECTED), 'state': dict(self.STATE)})
        acknowledged = acknowledge_disposal_abort(report, self.control())
        self.assertEqual(acknowledged['errors'], [], 'the intended rejection keeps no transport error')
        self.assertEqual(acknowledged['acknowledged_disposal_abort'], artifact, 'the observation stays visible')
        validate_fault(1, acknowledged, True, self.control(), 'initial-state')

    def test_rejection_paired_abort_mutations_stay_fatal(self):
        from spectator_browser import acknowledge_disposal_abort, validate_fault
        artifact = {**self.ARTIFACT, 'path': '/viewer'}
        base = self.browser(**{'requestFailures': [artifact], 'result': dict(self.REJECTED)})
        mutations = [
            ('page died mid-run', lambda report: report['result'].update(errors=['browser playback step'])),
            ('result is not a page decision', lambda report: report['result'].pop('passed')),
            ('unwaited control path', lambda report: report['requestFailures'][0].update(path='/admission')),
            ('mid-run playback failure', lambda report: report['result'].update(reason='browser playback step')),
        ]
        for name, mutate in mutations:
            with self.subTest(name=name):
                report = self.browser(**{'requestFailures': [dict(artifact)], 'result': dict(self.REJECTED)})
                mutate(report)
                self.assertIsNone(acknowledge_disposal_abort(report, self.control()).get('acknowledged_disposal_abort'),
                                  name + ' must stay unacknowledged')
                report['errors'] = []
                with self.assertRaises(ValueError, msg=name + ' fails the admission gate'):
                    validate_fault(1, report, True, self.control(), 'initial-state')


if __name__ == '__main__':
    unittest.main()
