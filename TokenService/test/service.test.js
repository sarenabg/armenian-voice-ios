'use strict';

const test = require('node:test');
const assert = require('node:assert');
const crypto = require('node:crypto');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const { createService } = require('../src/service');
const { MemoryStore } = require('../src/store');
const { sha256 } = require('../src/appAttest');
const { mintElevenLabsToken, mintGeminiToken } = require('../src/providers');

const APP_ID = 'TEAMID1234.com.sarenabgaryan.tests';

// Minimal CBOR writer for building test attestations.
function cbor(value) {
  const head = (major, length) => {
    if (length < 24) return Buffer.from([(major << 5) | length]);
    if (length < 256) return Buffer.from([(major << 5) | 24, length]);
    const buffer = Buffer.alloc(3);
    buffer[0] = (major << 5) | 25;
    buffer.writeUInt16BE(length, 1);
    return buffer;
  };
  if (Buffer.isBuffer(value)) return Buffer.concat([head(2, value.length), value]);
  if (typeof value === 'string') return Buffer.concat([head(3, Buffer.byteLength(value)), Buffer.from(value)]);
  if (Array.isArray(value)) return Buffer.concat([head(4, value.length), ...value.map(cbor)]);
  const entries = Object.entries(value);
  return Buffer.concat([head(5, entries.length), ...entries.flatMap(([k, v]) => [cbor(k), cbor(v)])]);
}

function openssl(args, cwd) {
  execFileSync('openssl', args, { cwd, stdio: ['ignore', 'pipe', 'pipe'] });
}

/** A throwaway CA that stands in for Apple's, so tests never need real device data. */
function makeAuthority() {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'attest-'));
  openssl(['ecparam', '-name', 'prime256v1', '-genkey', '-noout', '-out', 'root.key'], dir);
  openssl(['req', '-x509', '-new', '-key', 'root.key', '-subj', '/CN=Test Root', '-days', '2',
    '-addext', 'basicConstraints=critical,CA:TRUE', '-out', 'root.pem'], dir);
  openssl(['ecparam', '-name', 'prime256v1', '-genkey', '-noout', '-out', 'int.key'], dir);
  openssl(['req', '-new', '-key', 'int.key', '-subj', '/CN=Test Intermediate', '-out', 'int.csr'], dir);
  fs.writeFileSync(path.join(dir, 'int.ext'), 'basicConstraints=critical,CA:TRUE\n');
  openssl(['x509', '-req', '-in', 'int.csr', '-CA', 'root.pem', '-CAkey', 'root.key', '-CAcreateserial',
    '-days', '2', '-extfile', 'int.ext', '-out', 'int.pem'], dir);
  return { dir, rootPem: fs.readFileSync(path.join(dir, 'root.pem'), 'utf8') };
}

function makeDevice(authority, challenge, { appId = APP_ID, aaguid = 'appattest\0\0\0\0\0\0\0', counter = 0 } = {}) {
  const { dir } = authority;
  const name = crypto.randomBytes(4).toString('hex');
  openssl(['ecparam', '-name', 'prime256v1', '-genkey', '-noout', '-out', `${name}.key`], dir);
  const privateKey = crypto.createPrivateKey(fs.readFileSync(path.join(dir, `${name}.key`)));
  const spki = crypto.createPublicKey(privateKey).export({ type: 'spki', format: 'der' });
  const keyIdBytes = sha256(spki.subarray(spki.length - 65));

  const signCount = Buffer.alloc(4);
  signCount.writeUInt32BE(counter);
  const idLength = Buffer.alloc(2);
  idLength.writeUInt16BE(keyIdBytes.length);
  const authData = Buffer.concat([
    sha256(appId), Buffer.from([0x40]), signCount, Buffer.from(aaguid), idLength, keyIdBytes
  ]);

  const nonce = sha256(authData, sha256(Buffer.from(challenge)));
  const extension = Buffer.concat([Buffer.from('3024a1220420', 'hex'), nonce]).toString('hex');
  fs.writeFileSync(path.join(dir, `${name}.ext`), `1.2.840.113635.100.8.2=DER:${extension}\n`);
  openssl(['req', '-new', '-key', `${name}.key`, '-subj', '/CN=Device', '-out', `${name}.csr`], dir);
  openssl(['x509', '-req', '-in', `${name}.csr`, '-CA', 'int.pem', '-CAkey', 'int.key', '-CAcreateserial',
    '-days', '1', '-extfile', `${name}.ext`, '-outform', 'DER', '-out', `${name}.der`], dir);

  const intermediate = new crypto.X509Certificate(fs.readFileSync(path.join(dir, 'int.pem')));
  const attestation = cbor({
    fmt: 'apple-appattest',
    attStmt: { x5c: [fs.readFileSync(path.join(dir, `${name}.der`)), intermediate.raw], receipt: Buffer.from('r') },
    authData
  });
  return { privateKey, keyId: keyIdBytes.toString('base64'), attestation: attestation.toString('base64') };
}

function signRequest(device, clientData, counter, appId = APP_ID) {
  const signCount = Buffer.alloc(4);
  signCount.writeUInt32BE(counter);
  const authenticatorData = Buffer.concat([sha256(appId), Buffer.from([0x40]), signCount]);
  const nonce = sha256(authenticatorData, sha256(clientData));
  const signature = crypto.sign('sha256', nonce, device.privateKey);
  return cbor({ signature, authenticatorData }).toString('base64');
}

function setup(authority, overrides = {}) {
  const store = new MemoryStore();
  const minted = [];
  const service = createService({
    config: {
      appId: APP_ID,
      rootPem: authority.rootPem,
      challengeSecret: 'test-only-secret',
      elevenLabsKey: 'eleven-test',
      geminiKey: 'gemini-test',
      deviceDailyLimit: 3,
      globalDailyLimit: 100,
      allowDevelopment: false,
      ...overrides
    },
    store,
    mint: {
      elevenLabs: async (key) => { minted.push(key); return { token: 'el-token', expiresAt: 'later' }; },
      gemini: async (key) => { minted.push(key); return { token: 'auth_tokens/gm', expiresAt: 'later' }; }
    }
  });
  return { service, store, minted };
}

async function enroll(authority, service) {
  const { challenge } = service.challenge();
  const device = makeDevice(authority, challenge);
  await service.attest({ keyId: device.keyId, attestation: device.attestation, challenge });
  return device;
}

function tokenRequest(service, device, counter, serviceName = 'elevenLabs') {
  const { challenge } = service.challenge();
  const clientData = Buffer.from(JSON.stringify({ challenge, service: serviceName }));
  return {
    keyId: device.keyId,
    clientData: clientData.toString('base64'),
    assertion: signRequest(device, clientData, counter)
  };
}

async function rejects(promise, status, code) {
  await assert.rejects(promise, (error) => error.status === status && error.code === code);
}

const authority = makeAuthority();
test.after(() => fs.rmSync(authority.dir, { recursive: true, force: true }));

test('an attested device receives a speech token for each provider', async () => {
  const { service, minted } = setup(authority);
  const device = await enroll(authority, service);
  assert.deepStrictEqual(await service.speechToken(tokenRequest(service, device, 1)), { token: 'el-token', expiresAt: 'later' });
  assert.strictEqual((await service.speechToken(tokenRequest(service, device, 2, 'gemini'))).token, 'auth_tokens/gm');
  assert.deepStrictEqual(minted, ['eleven-test', 'gemini-test']);
});

test('without the Apple root certificate every token route refuses', async () => {
  const { service, minted } = setup(authority, { rootPem: '' });
  assert.throws(() => service.challenge(), (error) => error.status === 503);
  await rejects(service.speechToken({ keyId: 'x' }), 503, 'attestation_not_configured');
  assert.strictEqual(service.health().attestation, false);
  assert.deepStrictEqual(minted, []);
});

test('attestation from another CA is rejected', async () => {
  const other = makeAuthority();
  try {
    const { service } = setup(authority);
    const { challenge } = service.challenge();
    const device = makeDevice(other, challenge);
    await rejects(service.attest({ keyId: device.keyId, attestation: device.attestation, challenge }), 401, 'attestation_rejected');
  } finally {
    fs.rmSync(other.dir, { recursive: true, force: true });
  }
});

test('attestation for another app is rejected', async () => {
  const { service } = setup(authority);
  const { challenge } = service.challenge();
  const device = makeDevice(authority, challenge, { appId: 'OTHERTEAM1.com.other.app' });
  await rejects(service.attest({ keyId: device.keyId, attestation: device.attestation, challenge }), 401, 'attestation_rejected');
});

test('attestation made for a different challenge is rejected', async () => {
  const { service } = setup(authority);
  const first = service.challenge().challenge;
  const second = service.challenge().challenge;
  const device = makeDevice(authority, first);
  await rejects(service.attest({ keyId: device.keyId, attestation: device.attestation, challenge: second }), 401, 'attestation_rejected');
});

test('the development environment is refused unless enabled', async () => {
  const { service } = setup(authority);
  const { challenge } = service.challenge();
  const device = makeDevice(authority, challenge, { aaguid: 'appattestdevelop' });
  await rejects(service.attest({ keyId: device.keyId, attestation: device.attestation, challenge }), 401, 'attestation_rejected');

  const allowed = setup(authority, { allowDevelopment: true }).service;
  const next = allowed.challenge().challenge;
  const developer = makeDevice(authority, next, { aaguid: 'appattestdevelop' });
  assert.deepStrictEqual(await allowed.attest({ keyId: developer.keyId, attestation: developer.attestation, challenge: next }), { ok: true });
});

test('a key cannot be attested twice', async () => {
  const { service } = setup(authority);
  const { challenge } = service.challenge();
  const device = makeDevice(authority, challenge);
  await service.attest({ keyId: device.keyId, attestation: device.attestation, challenge });
  await rejects(service.attest({ keyId: device.keyId, attestation: device.attestation, challenge }), 409, 'already_attested');
});

test('a replayed signed request is rejected', async () => {
  const { service, minted } = setup(authority);
  const device = await enroll(authority, service);
  const request = tokenRequest(service, device, 1);
  await service.speechToken(request);
  await rejects(service.speechToken(request), 401, 'assertion_rejected');
  assert.strictEqual(minted.length, 1);
});

test('a request signed by a different key is rejected', async () => {
  const { service } = setup(authority);
  const device = await enroll(authority, service);
  const { challenge } = service.challenge();
  const attacker = makeDevice(authority, challenge);
  const clientData = Buffer.from(JSON.stringify({ challenge, service: 'elevenLabs' }));
  await rejects(service.speechToken({
    keyId: device.keyId,
    clientData: clientData.toString('base64'),
    assertion: signRequest(attacker, clientData, 5)
  }), 401, 'assertion_rejected');
});

test('an unknown device and a forged challenge are rejected', async () => {
  const { service } = setup(authority);
  const { challenge } = service.challenge();
  const stranger = makeDevice(authority, challenge);
  await rejects(service.speechToken(tokenRequest(service, stranger, 1)), 401, 'unknown_device');

  const device = await enroll(authority, service);
  const clientData = Buffer.from(JSON.stringify({ challenge: `${Date.now() + 9999}.abc.forged`, service: 'gemini' }));
  await rejects(service.speechToken({
    keyId: device.keyId,
    clientData: clientData.toString('base64'),
    assertion: signRequest(device, clientData, 1)
  }), 401, 'invalid_challenge');
});

test('an expired challenge is rejected', async () => {
  let time = Date.now();
  const store = new MemoryStore();
  const service = createService({
    config: { appId: APP_ID, rootPem: authority.rootPem, challengeSecret: 's', elevenLabsKey: 'k', geminiKey: 'k', deviceDailyLimit: 3, globalDailyLimit: 3 },
    store,
    mint: {},
    now: () => time
  });
  const { challenge } = service.challenge();
  const device = makeDevice(authority, challenge);
  time += 121000;
  await rejects(service.attest({ keyId: device.keyId, attestation: device.attestation, challenge }), 401, 'invalid_challenge');
});

test('daily device and service limits stop minting', async () => {
  const { service, minted } = setup(authority, { deviceDailyLimit: 2 });
  const device = await enroll(authority, service);
  await service.speechToken(tokenRequest(service, device, 1));
  await service.speechToken(tokenRequest(service, device, 2));
  await rejects(service.speechToken(tokenRequest(service, device, 3)), 429, 'device_limit');
  assert.strictEqual(minted.length, 2);

  const limited = setup(authority, { globalDailyLimit: 1 });
  const first = await enroll(authority, limited.service);
  const second = await enroll(authority, limited.service);
  await limited.service.speechToken(tokenRequest(limited.service, first, 1));
  await rejects(limited.service.speechToken(tokenRequest(limited.service, second, 1)), 429, 'service_limit');
});

test('a missing Gemini key is reported without minting', async () => {
  const { service, minted } = setup(authority, { geminiKey: '' });
  const device = await enroll(authority, service);
  await rejects(service.speechToken(tokenRequest(service, device, 1, 'gemini')), 503, 'provider_not_configured');
  assert.deepStrictEqual(minted, []);
  assert.strictEqual(service.health().gemini, false);
});

test('errors never contain a provider key', async () => {
  const store = new MemoryStore();
  const service = createService({
    config: { appId: APP_ID, rootPem: authority.rootPem, challengeSecret: 's', elevenLabsKey: 'super-secret', geminiKey: 'k', deviceDailyLimit: 3, globalDailyLimit: 3 },
    store,
    mint: { elevenLabs: async (key) => { throw new Error(`failed with ${key}`); } }
  });
  const device = await enroll(authority, service);
  await assert.rejects(service.speechToken(tokenRequest(service, device, 1)), (error) => {
    assert.strictEqual(error.code, 'provider_unavailable');
    assert.ok(!JSON.stringify({ message: error.message, code: error.code }).includes('super-secret'));
    return true;
  });
});

test('ElevenLabs minting calls the single-use endpoint with the server key', async () => {
  let call;
  const result = await mintElevenLabsToken('server-key', {
    now: () => 0,
    fetchImpl: async (url, options) => {
      call = { url, options };
      return { ok: true, json: async () => ({ token: 'single-use' }) };
    }
  });
  assert.strictEqual(call.url, 'https://api.elevenlabs.io/v1/single-use-token/realtime_scribe');
  assert.strictEqual(call.options.method, 'POST');
  assert.strictEqual(call.options.headers['xi-api-key'], 'server-key');
  assert.deepStrictEqual(result, { token: 'single-use', expiresAt: new Date(15 * 60000).toISOString() });
});

test('Gemini minting locks one use, the model, and verbatim Armenian', async () => {
  let config;
  const result = await mintGeminiToken('server-key', {
    now: () => 0,
    createClient: () => ({ authTokens: { create: async (request) => { config = request.config; return { name: 'auth_tokens/abc' }; } } })
  });
  assert.strictEqual(result.token, 'auth_tokens/abc');
  assert.strictEqual(config.uses, 1);
  assert.strictEqual(config.newSessionExpireTime, new Date(60000).toISOString());
  assert.strictEqual(config.liveConnectConstraints.model, 'gemini-3.5-transcribe-live');
  assert.deepStrictEqual(config.liveConnectConstraints.config.inputAudioTranscription, { languageCodes: ['hy-AM'], mode: 'VERBATIM' });
});
