'use strict';

const GEMINI_MODEL = 'gemini-3.5-transcribe-live';
const ELEVENLABS_TOKEN_MINUTES = 15;
/** The client has this long to open its Gemini session. */
const GEMINI_START_SECONDS = 60;
/** Slightly above the 10-minute Live API session cap. */
const GEMINI_SESSION_MINUTES = 11;

async function mintElevenLabsToken(apiKey, { fetchImpl = fetch, now = () => Date.now() } = {}) {
  const response = await fetchImpl('https://api.elevenlabs.io/v1/single-use-token/realtime_scribe', {
    method: 'POST',
    headers: { 'xi-api-key': apiKey },
    signal: AbortSignal.timeout(2000)
  });
  if (!response.ok) throw new Error(`ElevenLabs token request failed (${response.status})`);
  const body = await response.json();
  if (typeof body.token !== 'string' || !body.token) throw new Error('ElevenLabs returned no token');
  return { token: body.token, expiresAt: new Date(now() + ELEVENLABS_TOKEN_MINUTES * 60000).toISOString() };
}

async function mintGeminiToken(apiKey, { createClient, now = () => Date.now() } = {}) {
  const makeClient = createClient || ((key) => {
    const { GoogleGenAI } = require('@google/genai');
    return new GoogleGenAI({ apiKey: key, httpOptions: { apiVersion: 'v1beta' } });
  });
  const expiresAt = new Date(now() + GEMINI_SESSION_MINUTES * 60000).toISOString();
  const token = await makeClient(apiKey).authTokens.create({
    config: {
      uses: 1,
      expireTime: expiresAt,
      newSessionExpireTime: new Date(now() + GEMINI_START_SECONDS * 1000).toISOString(),
      liveConnectConstraints: {
        model: GEMINI_MODEL,
        config: {
          responseModalities: ['TEXT'],
          inputAudioTranscription: { languageCodes: ['hy-AM'], mode: 'VERBATIM' }
        }
      },
      httpOptions: { apiVersion: 'v1beta' }
    }
  });
  if (!token || typeof token.name !== 'string' || !token.name) throw new Error('Gemini returned no token');
  return { token: token.name, expiresAt };
}

module.exports = { mintElevenLabsToken, mintGeminiToken, GEMINI_MODEL };
