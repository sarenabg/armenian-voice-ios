'use strict';

// Builds the public pages: `node Website/build.js <output folder>`.
// The privacy page comes from the same source as the token service's copy, so they cannot differ.
const fs = require('node:fs');
const path = require('node:path');
const { renderPrivacyPolicy } = require('../TokenService/src/privacy');

const output = process.argv[2];
if (!output) {
  console.error('Usage: node Website/build.js <output folder>');
  process.exit(1);
}

const policy = renderPrivacyPolicy({ operator: 'Agentic Labs LLC', contactEmail: 'saren@agenticfi.wtf' });
if (!policy) throw new Error('Privacy policy details are missing');

const homeLink = '<main>\n<p class="back"><a href="/">Armenian Voice Typing</a> · <a href="/support">Support</a></p>';

fs.rmSync(output, { recursive: true, force: true });
fs.cpSync(path.join(__dirname, 'public'), output, { recursive: true });
fs.mkdirSync(path.join(output, 'privacy'), { recursive: true });
fs.writeFileSync(
  path.join(output, 'privacy', 'index.html'),
  policy.replace('</style>', '.back { margin: 0 0 24px; font-size: 15px; }\n</style>').replace('<main>', homeLink)
);
