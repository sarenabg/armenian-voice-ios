'use strict';

const { AsyncLocalStorage } = require('node:async_hooks');
const fs = require('node:fs');
const net = require('node:net');
const path = require('node:path');
const { app } = require('@azure/functions');
const { renderPrivacyPolicy } = require('../privacy');
const { createService, HttpError } = require('../service');
const { TableStore } = require('../store');
const { mintElevenLabsToken, mintGeminiToken, editTranscript } = require('../providers');

function readRootCertificate() {
  try {
    return fs.readFileSync(path.join(__dirname, '../../certs/Apple_App_Attestation_Root_CA.pem'), 'utf8');
  } catch {
    return ''; // Every token route then refuses requests.
  }
}

/** A Key Vault reference that has not resolved must count as "no key". */
function secret(name) {
  const value = process.env[name] || '';
  return value.startsWith('@Microsoft.KeyVault') || value === 'unset' ? '' : value;
}

/** A daily limit from app settings. A missing or malformed value falls back to the default. */
function dailyLimit(value, fallback) {
  const limit = Number(value);
  return value !== undefined && value !== '' && Number.isInteger(limit) && limit >= 0 ? limit : fallback;
}

const MAX_BODY_BYTES = 64 * 1024;

/** Reads a JSON body. The size is checked on the body itself, not only on its header. */
async function readJsonBody(request) {
  if (Number(request.headers.get('content-length') || 0) > MAX_BODY_BYTES) {
    throw new HttpError(413, 'too_large');
  }
  const text = await request.text().catch(() => '');
  if (Buffer.byteLength(text) > MAX_BODY_BYTES) throw new HttpError(413, 'too_large');
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

/** Expands an IPv6 address and keeps its /64, because one customer usually owns a whole /64. */
function ipv6Network(address) {
  const [head, tail = ''] = address.toLowerCase().split('%')[0].split('::');
  const left = head ? head.split(':') : [];
  const right = tail ? tail.split(':') : [];
  const missing = address.includes('::') ? 8 - left.length - right.length : 0;
  const groups = [...left, ...Array(Math.max(missing, 0)).fill('0'), ...right];
  return groups.slice(0, 4).map((group) => group.replace(/^0+(?=.)/, '')).join(':');
}

/**
 * The caller's network, for abuse limits. Azure's front end appends the real caller last, so
 * earlier entries can be forged. A missing or unreadable address shares one strict bucket.
 */
function clientNetwork(header) {
  const last = String(header || '').split(',').pop().trim();
  const bracketed = last.match(/^\[([^\]]+)\](?::\d+)?$/);
  const withPort = last.match(/^(\d{1,3}(?:\.\d{1,3}){3}):\d+$/);
  const address = bracketed ? bracketed[1] : withPort ? withPort[1] : last;
  const mapped = address.match(/^::ffff:(\d{1,3}(?:\.\d{1,3}){3})$/i);
  if (mapped && net.isIPv4(mapped[1])) return mapped[1];
  if (net.isIPv4(address)) return address;
  if (net.isIPv6(address) && !address.includes('.')) return ipv6Network(address);
  return 'unknown';
}

// The service outlives each request, so its log must follow the request that is running.
const requestContext = new AsyncLocalStorage();

let service;
function getService() {
  if (!service) {
    service = createService({
      config: {
        appId: process.env.APPLE_APP_ID || '',
        rootPem: readRootCertificate(),
        challengeSecret: secret('CHALLENGE_SECRET'),
        elevenLabsKey: secret('ELEVENLABS_API_KEY'),
        geminiKey: secret('GEMINI_API_KEY'),
        deviceDailyLimit: dailyLimit(process.env.DEVICE_DAILY_LIMIT, 200),
        globalDailyLimit: dailyLimit(process.env.GLOBAL_DAILY_LIMIT, 3000),
        networkDailyLimit: dailyLimit(process.env.NETWORK_DAILY_LIMIT, 1000),
        newDevicesPerNetwork: dailyLimit(process.env.NEW_DEVICES_PER_NETWORK, 10),
        newDevicesDaily: dailyLimit(process.env.NEW_DEVICES_DAILY, 300),
        allowDevelopment: process.env.ALLOW_APP_ATTEST_DEVELOPMENT === 'true'
      },
      store: new TableStore(process.env.TABLE_ACCOUNT_NAME),
      mint: { elevenLabs: mintElevenLabsToken, gemini: mintGeminiToken },
      editText: editTranscript,
      log: (message) => requestContext.getStore()?.warn(message)
    });
  }
  return service;
}

function route(handler) {
  return (request, context) => requestContext.run(context, async () => {
    try {
      const body = request.method === 'POST' ? await readJsonBody(request) : null;
      const network = clientNetwork(request.headers.get('x-forwarded-for'));
      const result = await handler(getService(), body, network);
      return { status: 200, jsonBody: result, headers: { 'Cache-Control': 'no-store' } };
    } catch (error) {
      if (error instanceof HttpError) {
        context.warn(`${new URL(request.url).pathname} returned ${error.status} ${error.code}`);
        return { status: error.status, jsonBody: { error: error.code }, headers: { 'Cache-Control': 'no-store' } };
      }
      context.error(`Unhandled error: ${error.message}`);
      return { status: 500, jsonBody: { error: 'server_error' } };
    }
  });
}

app.http('health', {
  methods: ['GET'], authLevel: 'anonymous', route: 'health',
  handler: route((svc) => svc.health())
});
app.http('challenge', {
  methods: ['POST'], authLevel: 'anonymous', route: 'v1/challenge',
  handler: route((svc) => svc.challenge())
});
app.http('attest', {
  methods: ['POST'], authLevel: 'anonymous', route: 'v1/attest',
  handler: route((svc, body, network) => svc.attest(body, network))
});
app.http('speechToken', {
  methods: ['POST'], authLevel: 'anonymous', route: 'v1/speech-token',
  handler: route((svc, body, network) => svc.speechToken(body, network))
});
app.http('keyboardPass', {
  methods: ['POST'], authLevel: 'anonymous', route: 'v1/keyboard-pass',
  handler: route((svc, body) => svc.keyboardPass(body))
});
app.http('keyboardSpeechToken', {
  methods: ['POST'], authLevel: 'anonymous', route: 'v1/keyboard-speech-token',
  handler: route((svc, body, network) => svc.keyboardSpeechToken(body, network))
});
app.http('keyboardEditText', {
  methods: ['POST'], authLevel: 'anonymous', route: 'v1/keyboard-edit-text',
  handler: route((svc, body, network) => svc.keyboardEditText(body, network))
});
app.http('privacy', {
  methods: ['GET'], authLevel: 'anonymous', route: 'privacy',
  handler: async () => {
    const page = renderPrivacyPolicy({
      operator: process.env.PRIVACY_OPERATOR,
      contactEmail: process.env.PRIVACY_CONTACT_EMAIL
    });
    if (!page) {
      return {
        status: 503,
        body: 'The privacy policy is not available yet.',
        headers: { 'Content-Type': 'text/plain; charset=utf-8', 'Cache-Control': 'no-store' }
      };
    }
    return {
      status: 200,
      body: page,
      headers: {
        'Content-Type': 'text/html; charset=utf-8',
        'Cache-Control': 'public, max-age=3600',
        'Content-Security-Policy': "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'",
        'X-Content-Type-Options': 'nosniff'
      }
    };
  }
});

module.exports = { clientNetwork, dailyLimit, readJsonBody };
