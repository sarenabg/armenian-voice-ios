'use strict';

const crypto = require('node:crypto');
const { verifyAttestation, verifyAssertion } = require('./appAttest');

const CHALLENGE_SECONDS = 120;
const SERVICES = new Set(['elevenLabs', 'gemini']);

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
 *           deviceDailyLimit, globalDailyLimit, allowDevelopment }
 * mint: { elevenLabs(key), gemini(key) }
 */
function createService({ config, store, mint, now = () => Date.now(), log = () => {} }) {
  const attestationReady = () => Boolean(config.rootPem && config.appId && config.challengeSecret);
  const requireAttestation = () => {
    if (!attestationReady()) throw new HttpError(503, 'attestation_not_configured');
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

    async attest(body) {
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

      if (!(await store.createDevice(keyId, verified.publicKey))) {
        throw new HttpError(409, 'already_attested');
      }
      return { ok: true };
    },

    async speechToken(body) {
      requireAttestation();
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
      if (!SERVICES.has(request.service)) throw new HttpError(400, 'invalid_request');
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

      const providerKey = request.service === 'elevenLabs' ? config.elevenLabsKey : config.geminiKey;
      if (!providerKey) throw new HttpError(503, 'provider_not_configured');

      const day = new Date(now()).toISOString().slice(0, 10);
      const used = device.day === day ? device.count : 0;
      if (used >= config.deviceDailyLimit) throw new HttpError(429, 'device_limit');

      // Conditional write, so one signed request can never be spent twice.
      const saved = await store.updateDevice({ ...device, counter, day, count: used + 1 });
      if (!saved) throw new HttpError(409, 'retry');
      if (!(await store.takeGlobalSlot(day, config.globalDailyLimit))) {
        throw new HttpError(429, 'service_limit');
      }

      try {
        return await mint[request.service](providerKey);
      } catch (error) {
        log(`Token mint failed for ${request.service}: ${error.message}`);
        throw new HttpError(502, 'provider_unavailable');
      }
    }
  };
}

module.exports = { createService, HttpError };
