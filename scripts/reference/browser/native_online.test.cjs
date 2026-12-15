// Value: protects=the native witness classifies only the guarded ERR_UNAVAILABLE close read;
// fails_when=the line is accepted in another phase, on a non-initiator page, or before recovery assertions;
// why_new=native_online.cjs had no Node test for console classification; seam=pure classifier exports.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const { auditCloseDiagnostics, classifyConsoleText, closeDiagnosticAccepted } = require('./native_online.cjs');

// Observed on seat 2 in run 49057106475, artifact 16651519351.
const ENGINE_UNAVAILABLE = 'ERROR: Method/function failed. Returning: ERR_UNAVAILABLE';
const observed = { text: ENGINE_UNAVAILABLE, phase: 'physical channel close', recovery: true, initiator: true };

test('the elevated engine read is deferred only on the initiating recovery page during the injected close', () => {
  assert.deepEqual(classifyConsoleText(observed), { diagnostic: observed });
  const controls = {
    phase: { phase: 'warmup' },
    initiator: { initiator: false },
    recovery: { recovery: false },
    bare: { text: 'ERROR: ERR_UNAVAILABLE' },
    script: { text: 'SCRIPT ERROR: Method/function failed. Returning: ERR_UNAVAILABLE' },
    adjacent: { text: 'ERROR: Method/function failed. Returning: ERR_BUSY' },
  };
  for (const [name, change] of Object.entries(controls)) {
    const control = { ...observed, ...change };
    assert.deepEqual(classifyConsoleText(control), { error: control }, `${name} control must stay fatal`);
  }
  assert.equal(classifyConsoleText({ ...observed, text: 'native relay warmup checkpoint' }), null);
});

test('the elevated engine read is accepted only after the room close and recovery assertions pass', () => {
  assert.equal(closeDiagnosticAccepted(observed, false), false);
  assert.equal(closeDiagnosticAccepted(observed, true), true);
  const controls = {
    phase: { phase: 'replacement Offers' },
    initiator: { initiator: false },
    recovery: { recovery: false },
    text: { text: 'ERROR: ERR_UNAVAILABLE' },
  };
  for (const [name, change] of Object.entries(controls)) {
    assert.equal(closeDiagnosticAccepted({ ...observed, ...change }, true), false, `${name} control must stay rejected`);
  }
  assert.equal(auditCloseDiagnostics([{ ...observed }], false)[0].accepted, false);
  assert.equal(auditCloseDiagnostics([{ ...observed }], true)[0].accepted, true);
  assert.equal(auditCloseDiagnostics([{ ...observed, phase: 'replacement Offers' }], true)[0].accepted, false);
});
