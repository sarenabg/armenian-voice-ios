'use strict';

const crypto = require('node:crypto');
const { verifyAttestation, verifyAssertion } = require('./appAttest');

const CHALLENGE_SECONDS = 120;
const SERVICES = new Set(['elevenLabs', 'gemini']);
const KEYBOARD_PASS_PURPOSE = 'keyboardPass';
// A keyboard cannot open its app to renew this, so it must outlast normal gaps in app use.
const KEYBOARD_PASS_SECONDS = 30 * 24 * 60 * 60;
const MAX_EDIT_CHARACTERS = 8000;
/** `rewrite` turns rambling speech into a short, well-written version. */
const PUNCTUATION_STYLES = new Set(['full', 'light', 'rewrite']);

class HttpError extends Error {
  constructor(status, code) {
    super(code);
    this.status = status;
    this.code = code;
  }
}

function hmac(secret, value) {
  return crypto.createHmac('sha256', secret).update(value).digest('base64url');
}

function issueChallenge(secret, now) {
  const payload = `${now + CHALLENGE_SECONDS * 1000}.${crypto.randomBytes(18).toString('base64url')}`;
  return `${payload}.${hmac(secret, payload)}`;
}

function isValidChallenge(secret, challenge, now) {
  if (typeof challenge !== 'string' || challenge.length > 200) return false;
  const parts = challenge.split('.');
  if (parts.length !== 3) return false;
  const payload = `${parts[0]}.${parts[1]}`;
  const expected = Buffer.from(hmac(secret, payload));
  const actual = Buffer.from(parts[2]);
  if (expected.length !== actual.length || !crypto.timingSafeEqual(expected, actual)) return false;
  const expires = Number(parts[0]);
  return Number.isFinite(expires) && now <= expires;
}

/** The pass key is derived separately, so a challenge can never be read as a pass. */
function passKey(secret) {
  return crypto.createHmac('sha256', secret).update('keyboard-pass-v1').digest();
}

function issueKeyboardPass(secret, keyId, now) {
  const expires = now + KEYBOARD_PASS_SECONDS * 1000;
  const payload = `${expires}.${keyId}`;
  return {
    pass: `${payload}.${hmac(passKey(secret), payload)}`,
    expiresAt: new Date(expires).toISOString()
  };
}

/** Returns the device key ID of a valid, unexpired pass, or null. */
function readKeyboardPass(secret, pass, now) {
  if (typeof pass !== 'string' || pass.length > 200) return null;
  const parts = pass.split('.');
  if (parts.length !== 3) return null;
  const expected = Buffer.from(hmac(passKey(secret), `${parts[0]}.${parts[1]}`));
  const actual = Buffer.from(parts[2]);
  if (expected.length !== actual.length || !crypto.timingSafeEqual(expected, actual)) return null;
  const expires = Number(parts[0]);
  return Number.isFinite(expires) && now <= expires ? parts[1] : null;
}

function base64Field(value, maxBytes) {
  if (typeof value !== 'string' || value.length === 0 || value.length > maxBytes * 2) {
    throw new HttpError(400, 'invalid_request');
  }
  const decoded = Buffer.from(value, 'base64');
  if (decoded.length === 0 || decoded.length > maxBytes) throw new HttpError(400, 'invalid_request');
  return decoded;
}

/**
 * config: { appId, rootPem, challengeSecret, elevenLabsKey, geminiKey,
 *           deviceDailyLimit, globalDailyLimit, networkDailyLimit,
 *           newDevicesPerNetwork, newDevicesDaily, allowDevelopment }
 * mint: { elevenLabs(key), gemini(key) }
 *
 * Methods that spend or register take the caller's network. Tests may leave it out.
 */
function createService({ config, store, mint, editText, now = () => Date.now(), log = () => {} }) {
  const attestationReady = () => Boolean(config.rootPem && config.appId && config.challengeSecret);
  const requireAttestation = () => {
    if (!attestationReady()) throw new HttpError(503, 'attestation_not_configured');
  };

  /** Checks a request signed with App Attest and returns what it asked for. */
  const verifySigned = async (body, isAllowed) => {
    const { keyId, assertion, clientData } = body || {};
    const keyBytes = base64Field(keyId, 64);
    if (keyBytes.length !== 32) throw new HttpError(400, 'invalid_request');
    const assertionBytes = base64Field(assertion, 4 * 1024);
    const clientDataBytes = base64Field(clientData, 1024);

    let request;
    try {
      request = JSON.parse(clientDataBytes.toString('utf8'));
    } catch {
      throw new HttpError(400, 'invalid_request');
    }
    if (!request || !isAllowed(request.service)) throw new HttpError(400, 'invalid_request');
    if (!isValidChallenge(config.challengeSecret, request.challenge, now())) {
      throw new HttpError(401, 'invalid_challenge');
    }

    const device = await store.getDevice(keyId);
    if (!device) throw new HttpError(401, 'unknown_device');

    let counter;
    try {
      counter = verifyAssertion({
        assertion: assertionBytes,
        clientData: clientDataBytes,
        publicKey: device.publicKey,
        previousCounter: device.counter,
        appId: config.appId
      });
    } catch (error) {
      log(`Assertion rejected: ${error.message}`);
      throw new HttpError(401, 'assertion_rejected');
    }
    return { request, device, counter };
  };

  const today = () => new Date(now()).toISOString().slice(0, 10);

  /** The raw address is never stored. The hash changes daily, so days cannot be linked. */
  const networkHash = (network, day) => crypto
    .createHmac('sha256', config.challengeSecret)
    .update(`network-v1|${day}|${network}`)
    .digest('hex')
    .slice(0, 32);

  /** Counts one provider call against the daily limits. */
  const spend = async (device, counter, network) => {
    const day = today();
    const used = device.day === day ? device.count : 0;
    // Written so a limit that is missing or not a number refuses, instead of allowing everything.
    if (!(used < config.deviceDailyLimit)) throw new HttpError(429, 'device_limit');

    // Conditional write, so one signed request can never be spent twice.
    const saved = await store.updateDevice({ ...device, counter, day, count: used + 1 });
    if (!saved) throw new HttpError(409, 'retry');
    // One network cannot use up the limit that every user shares.
    if (network !== undefined
        && !(await store.takeDailySlot(`net-${day}-${networkHash(network, day)}`, config.networkDailyLimit))) {
      throw new HttpError(429, 'network_limit');
    }
    if (!(await store.takeGlobalSlot(day, config.globalDailyLimit))) {
      throw new HttpError(429, 'service_limit');
    }
  };

  /** New identities reset the per-device limit, so how fast they can appear is capped. */
  const takeRegistrationSlot = async (network) => {
    if (network === undefined) return;
    const day = today();
    if (!(await store.takeDailySlot(`new-${day}-${networkHash(network, day)}`, config.newDevicesPerNetwork))
        || !(await store.takeDailySlot(`new-${day}`, config.newDevicesDaily))) {
      throw new HttpError(429, 'registration_limit');
    }
  };

  const spendAndMint = async (serviceName, device, counter, network) => {
    const providerKey = serviceName === 'elevenLabs' ? config.elevenLabsKey : config.geminiKey;
    if (!providerKey) throw new HttpError(503, 'provider_not_configured');
    await spend(device, counter, network);

    try {
      return await mint[serviceName](providerKey);
    } catch (error) {
      log(`Token mint failed for ${serviceName}: ${error.message}`);
      throw new HttpError(502, 'provider_unavailable');
    }
  };

  return {
    health() {
      return {
        ok: true,
        attestation: attestationReady(),
        elevenLabs: Boolean(config.elevenLabsKey),
        gemini: Boolean(config.geminiKey)
      };
    },

    challenge() {
      requireAttestation();
      return { challenge: issueChallenge(config.challengeSecret, now()) };
    },

    async attest(body, network) {
      requireAttestation();
      const { keyId, attestation, challenge } = body || {};
      const keyBytes = base64Field(keyId, 64);
      if (keyBytes.length !== 32) throw new HttpError(400, 'invalid_request');
      const attestationBytes = base64Field(attestation, 32 * 1024);
      if (!isValidChallenge(config.challengeSecret, challenge, now())) {
        throw new HttpError(401, 'invalid_challenge');
      }

      let verified;
      try {
        verified = verifyAttestation({
          attestation: attestationBytes,
          keyId,
          challenge,
          appId: config.appId,
          rootPem: config.rootPem,
          now: new Date(now()),
          allowDevelopment: config.allowDevelopment
        });
      } catch (error) {
        log(`Attestation rejected: ${error.message}`);
        throw new HttpError(401, 'attestation_rejected');
      }

      // Checked first, so repeating a known key cannot use up the registration limit.
      if (await store.getDevice(keyId)) throw new HttpError(409, 'already_attested');
      await takeRegistrationSlot(network);
      if (!(await store.createDevice(keyId, verified.publicKey))) {
        throw new HttpError(409, 'already_attested');
      }
      return { ok: true };
    },

    async speechToken(body, network) {
      requireAttestation();
      const { request, device, counter } = await verifySigned(body, (name) => SERVICES.has(name));
      return spendAndMint(request.service, device, counter, network);
    },

    /** App Attest does not run in keyboards, so the app gets a 30-day pass for this device. */
    async keyboardPass(body) {
      requireAttestation();
      const { device, counter } = await verifySigned(body, (name) => name === KEYBOARD_PASS_PURPOSE);
      if (!(await store.updateDevice({ ...device, counter }))) throw new HttpError(409, 'retry');
      return issueKeyboardPass(config.challengeSecret, device.keyId, now());
    },

    async keyboardSpeechToken(body, network) {
      requireAttestation();
      const { pass, service: serviceName } = body || {};
      if (!SERVICES.has(serviceName)) throw new HttpError(400, 'invalid_request');
      const keyId = readKeyboardPass(config.challengeSecret, pass, now());
      if (!keyId) throw new HttpError(401, 'invalid_pass');
      const device = await store.getDevice(keyId);
      if (!device) throw new HttpError(401, 'invalid_pass');
      return spendAndMint(serviceName, device, device.counter, network);
    },

    /** Optional AI cleanup. The text is never logged or stored here. */
    async keyboardEditText(body, network) {
      requireAttestation();
      const { pass, text, punctuation } = body || {};
      if (typeof text !== 'string' || !text.trim() || text.length > MAX_EDIT_CHARACTERS
          || !PUNCTUATION_STYLES.has(punctuation)) {
        throw new HttpError(400, 'invalid_request');
      }
      const keyId = readKeyboardPass(config.challengeSecret, pass, now());
      if (!keyId) throw new HttpError(401, 'invalid_pass');
      const device = await store.getDevice(keyId);
      if (!device) throw new HttpError(401, 'invalid_pass');
      if (!config.geminiKey || !editText) throw new HttpError(503, 'provider_not_configured');
      await spend(device, device.counter, network);

      try {
        return { text: await editText(config.geminiKey, text, punctuation) };
      } catch (error) {
        log(`Text edit failed: ${error.name}`);
        throw new HttpError(502, 'provider_unavailable');
      }
    }
  };
}

module.exports = { createService, HttpError };
