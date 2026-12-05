'use strict';

const test = require('node:test');
const assert = require('node:assert');
const crypto = require('node:crypto');
const { createService } = require('../src/service');
const { MemoryStore } = require('../src/store');
const { dailyLimit, readJsonBody } = require('../src/functions/http');

const SECRET = 'test-only-secret';

/** A pass signed the way the service signs it, for a device already in the store. */
function passFor(keyId) {
  const key = crypto.createHmac('sha256', SECRET).update('keyboard-pass-v1').digest();
  const payload = `${Date.now() + 60000}.${keyId}`;
  return `${payload}.${crypto.createHmac('sha256', key).update(payload).digest('base64url')}`;
}

async function serviceWithLimits(limits) {
  const store = new MemoryStore();
  const minted = [];
  await store.createDevice('device-key', 'public-key');
  const service = createService({
    config: {
      appId: 'TEAMID1234.com.sarenabgaryan.tests', rootPem: 'pem', challengeSecret: SECRET,
      elevenLabsKey: 'eleven-test', geminiKey: 'gemini-test', allowDevelopment: false, ...limits
    },
    store,
    mint: { elevenLabs: async () => { minted.push('el'); return { token: 'el-token' }; } }
  });
  return { service, minted };
}

function request(body, headers = {}) {
  return { headers: new Headers(headers), text: async () => body };
}

test('a daily limit that is not a number refuses instead of allowing everything', async () => {
  for (const limits of [
    { deviceDailyLimit: NaN, globalDailyLimit: 100 },
    { deviceDailyLimit: undefined, globalDailyLimit: 100 },
    { deviceDailyLimit: 100, globalDailyLimit: NaN }
  ]) {
    const { service, minted } = await serviceWithLimits(limits);
    await assert.rejects(
      service.keyboardSpeechToken({ pass: passFor('device-key'), service: 'elevenLabs' }),
      (error) => error.status === 429
    );
    assert.deepStrictEqual(minted, []);
  }

  const { service, minted } = await serviceWithLimits({ deviceDailyLimit: 1, globalDailyLimit: 1 });
  assert.strictEqual((await service.keyboardSpeechToken({ pass: passFor('device-key'), service: 'elevenLabs' })).token, 'el-token');
  assert.deepStrictEqual(minted, ['el']);
});

test('a malformed limit setting falls back to the default', () => {
  assert.strictEqual(dailyLimit('200', 5), 200);
  assert.strictEqual(dailyLimit('0', 5), 0);
  for (const value of [undefined, '', 'unlimited', '-1', '1.5', 'NaN']) {
    assert.strictEqual(dailyLimit(value, 5), 5);
  }
});

test('the body size limit applies to the body itself, not only to its header', async () => {
  assert.deepStrictEqual(await readJsonBody(request('{"service":"gemini"}')), { service: 'gemini' });
  assert.strictEqual(await readJsonBody(request('not json')), null);
  assert.strictEqual(await readJsonBody(request('')), null);

  const large = JSON.stringify({ text: 'ա'.repeat(40 * 1024) });
  await assert.rejects(readJsonBody(request(large)), (error) => error.status === 413 && error.code === 'too_large');
  await assert.rejects(
    readJsonBody(request('{}', { 'content-length': String(70 * 1024) })),
    (error) => error.status === 413
  );
});
