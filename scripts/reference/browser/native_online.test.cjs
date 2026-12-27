// Value: protects=the native witness classifies only the guarded ERR_UNAVAILABLE close read on one injected pair endpoint;
// fails_when=the line is accepted in another phase, away from the pair, with zero or two roles, or before recovery assertions;
// why_new=native_online.cjs had no Node test for console classification; seam=pure classifier exports.
const assert = require('node:assert/strict');
const { test } = require('node:test');
const { auditCloseDiagnostics, classifyConsoleText, closeDiagnosticAccepted } = require('./native_online.cjs');

// Observed on page index 2 in run 49057106475, artifact 16651519351.
const ENGINE_UNAVAILABLE = 'ERROR: Method/function failed. Returning: ERR_UNAVAILABLE';
const closer = { text: ENGINE_UNAVAILABLE, phase: 'physical channel close', recovery: true, initiator: true, recipient: false };
// Observed on page index 1 in run 52040559813, artifact 17949000212.
const recipient = { text: ENGINE_UNAVAILABLE, phase: 'physical channel close', recovery: true, initiator: false, recipient: true };
const roles = [['closer', closer], ['recipient', recipient]];

test('the elevated engine read is deferred only on one injected pair endpoint during the recovery close', () => {
  for (const [role, observation] of roles) {
    assert.deepEqual(classifyConsoleText(observation), { diagnostic: observation });
    const controls = {
      phase: { phase: 'warmup' },
      participant: { initiator: false, recipient: false },
      both: { initiator: true, recipient: true },
      missingRecipient: { recipient: undefined },
      missingInitiator: { initiator: undefined },
      recovery: { recovery: false },
      bare: { text: 'ERROR: ERR_UNAVAILABLE' },
      script: { text: 'SCRIPT ERROR: Method/function failed. Returning: ERR_UNAVAILABLE' },
      adjacent: { text: 'ERROR: Method/function failed. Returning: ERR_BUSY' },
    };
    for (const [name, change] of Object.entries(controls)) {
      const control = { ...observation, ...change };
      assert.deepEqual(classifyConsoleText(control), { error: control }, `${name} control must stay fatal for ${role}`);
    }
    assert.equal(classifyConsoleText({ ...observation, text: 'native relay warmup checkpoint' }), null);
  }
});

test('the elevated engine read is accepted only after the room close and recovery assertions pass', () => {
  for (const [role, observation] of roles) {
    assert.equal(closeDiagnosticAccepted(observation, false), false, `${role} needs a passed room`);
    assert.equal(closeDiagnosticAccepted(observation, true), true, `${role} is valid after a passed room`);
    const controls = {
      phase: { phase: 'replacement Offers' },
      participant: { initiator: false, recipient: false },
      both: { initiator: true, recipient: true },
      missingRecipient: { recipient: undefined },
      missingInitiator: { initiator: undefined },
      recovery: { recovery: false },
      text: { text: 'ERROR: ERR_UNAVAILABLE' },
    };
    for (const [name, change] of Object.entries(controls)) {
      assert.equal(closeDiagnosticAccepted({ ...observation, ...change }, true), false,
        `${name} control must stay rejected for ${role}`);
    }
  }
  assert.equal(auditCloseDiagnostics([{ ...closer }], false)[0].accepted, false);
  assert.equal(auditCloseDiagnostics([{ ...closer }], true)[0].accepted, true);
  assert.equal(auditCloseDiagnostics([{ ...recipient }], true)[0].accepted, true);
  assert.equal(auditCloseDiagnostics([{ ...closer, phase: 'replacement Offers' }], true)[0].accepted, false);
});
