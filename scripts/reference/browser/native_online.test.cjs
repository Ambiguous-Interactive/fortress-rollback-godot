// Value: protects=the native witness classifies only the guarded ERR_UNAVAILABLE close read on an injected pair endpoint;
// fails_when=the line is accepted in another phase, away from the injected pair, or before recovery assertions;
// why_new=native_online.cjs had no Node test for console classification; seam=pure classifier exports.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const { auditCloseDiagnostics, classifyConsoleText, closeDiagnosticAccepted } = require('./native_online.cjs');

// Observed on page index 2 in run 49057106475, artifact 16651519351.
const ENGINE_UNAVAILABLE = 'ERROR: Method/function failed. Returning: ERR_UNAVAILABLE';
const closer = { text: ENGINE_UNAVAILABLE, phase: 'physical channel close', recovery: true, initiator: true, recipient: false };
// Observed on page index 1 in run 52040559813, artifact 17949000212.
const recipient = { text: ENGINE_UNAVAILABLE, phase: 'physical channel close', recovery: true, initiator: false, recipient: true };

test('the elevated engine read is deferred only on an injected pair endpoint during the recovery close', () => {
  assert.deepEqual(classifyConsoleText(closer), { diagnostic: closer });
  assert.deepEqual(classifyConsoleText(recipient), { diagnostic: recipient });
  const controls = {
    phase: { phase: 'warmup' },
    participant: { initiator: false, recipient: false },
    recovery: { recovery: false },
    bare: { text: 'ERROR: ERR_UNAVAILABLE' },
    script: { text: 'SCRIPT ERROR: Method/function failed. Returning: ERR_UNAVAILABLE' },
    adjacent: { text: 'ERROR: Method/function failed. Returning: ERR_BUSY' },
  };
  for (const [name, change] of Object.entries(controls)) {
    const control = { ...closer, ...change };
    assert.deepEqual(classifyConsoleText(control), { error: control }, `${name} control must stay fatal`);
  }
  assert.equal(classifyConsoleText({ ...closer, text: 'native relay warmup checkpoint' }), null);
});

test('the elevated engine read is accepted only after the room close and recovery assertions pass', () => {
  assert.equal(closeDiagnosticAccepted(closer, false), false);
  assert.equal(closeDiagnosticAccepted(recipient, false), false);
  assert.equal(closeDiagnosticAccepted(closer, true), true);
  assert.equal(closeDiagnosticAccepted(recipient, true), true);
  const controls = {
    phase: { phase: 'replacement Offers' },
    participant: { initiator: false, recipient: false },
    recovery: { recovery: false },
    text: { text: 'ERROR: ERR_UNAVAILABLE' },
  };
  for (const [name, change] of Object.entries(controls)) {
    assert.equal(closeDiagnosticAccepted({ ...closer, ...change }, true), false, `${name} control must stay rejected`);
  }
  assert.equal(auditCloseDiagnostics([{ ...closer }], false)[0].accepted, false);
  assert.equal(auditCloseDiagnostics([{ ...closer }], true)[0].accepted, true);
  assert.equal(auditCloseDiagnostics([{ ...recipient }], true)[0].accepted, true);
  assert.equal(auditCloseDiagnostics([{ ...closer, phase: 'replacement Offers' }], true)[0].accepted, false);
});
