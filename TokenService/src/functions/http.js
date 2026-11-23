'use strict';

const fs = require('node:fs');
const path = require('node:path');
const { app } = require('@azure/functions');
const { createService, HttpError } = require('../service');
const { TableStore } = require('../store');
const { mintElevenLabsToken, mintGeminiToken } = require('../providers');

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

let service;
function getService(context) {
  if (!service) {
    service = createService({
      config: {
        appId: process.env.APPLE_APP_ID || '',
        rootPem: readRootCertificate(),
        challengeSecret: secret('CHALLENGE_SECRET'),
        elevenLabsKey: secret('ELEVENLABS_API_KEY'),
        geminiKey: secret('GEMINI_API_KEY'),
        deviceDailyLimit: Number(process.env.DEVICE_DAILY_LIMIT || 200),
        globalDailyLimit: Number(process.env.GLOBAL_DAILY_LIMIT || 3000),
        allowDevelopment: process.env.ALLOW_APP_ATTEST_DEVELOPMENT === 'true'
      },
      store: new TableStore(process.env.TABLE_ACCOUNT_NAME),
      mint: { elevenLabs: mintElevenLabsToken, gemini: mintGeminiToken },
      log: (message) => context.warn(message)
    });
  }
  return service;
}

function route(handler) {
  return async (request, context) => {
    try {
      const contentLength = Number(request.headers.get('content-length') || 0);
      if (contentLength > 64 * 1024) throw new HttpError(413, 'too_large');
      const body = request.method === 'POST' ? await request.json().catch(() => null) : null;
      const result = await handler(getService(context), body);
      return { status: 200, jsonBody: result, headers: { 'Cache-Control': 'no-store' } };
    } catch (error) {
      if (error instanceof HttpError) {
        return { status: error.status, jsonBody: { error: error.code }, headers: { 'Cache-Control': 'no-store' } };
      }
      context.error(`Unhandled error: ${error.message}`);
      return { status: 500, jsonBody: { error: 'server_error' } };
    }
  };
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
  handler: route((svc, body) => svc.attest(body))
});
app.http('speechToken', {
  methods: ['POST'], authLevel: 'anonymous', route: 'v1/speech-token',
  handler: route((svc, body) => svc.speechToken(body))
});
