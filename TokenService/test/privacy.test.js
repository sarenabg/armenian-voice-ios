'use strict';

const test = require('node:test');
const assert = require('node:assert');
const { renderPrivacyPolicy } = require('../src/privacy');
const { clientNetwork } = require('../src/functions/http');

test('the policy is not published without an operator and a valid contact', () => {
  assert.strictEqual(renderPrivacyPolicy({}), null);
  assert.strictEqual(renderPrivacyPolicy({ operator: 'Example', contactEmail: '' }), null);
  assert.strictEqual(renderPrivacyPolicy({ operator: '', contactEmail: 'help@example.test' }), null);
  assert.strictEqual(renderPrivacyPolicy({ operator: 'Example', contactEmail: 'not-an-email' }), null);
});

test('the policy names who receives voice and escapes its settings', () => {
  const page = renderPrivacyPolicy({ operator: 'A & <B>', contactEmail: 'help@example.test' });
  assert.ok(page.includes('A &amp; &lt;B&gt;'));
  assert.ok(!page.includes('<B>'));
  assert.ok(page.includes('mailto:help@example.test'));
  for (const provider of ['ElevenLabs', 'Google', 'Gemini']) assert.ok(page.includes(provider));
  assert.ok(page.includes('lang="hy"'));
});

test('only the address added by the front end counts as the caller', () => {
  assert.strictEqual(clientNetwork('203.0.113.9:443'), '203.0.113.9');
  assert.strictEqual(clientNetwork('1.1.1.1, 203.0.113.9:443'), '203.0.113.9');
  assert.strictEqual(clientNetwork('::ffff:203.0.113.9'), '203.0.113.9');
});

test('addresses in one IPv6 customer block count as one network', () => {
  const first = clientNetwork('[2001:db8:1:2:aaaa::1]:443');
  assert.strictEqual(first, '2001:db8:1:2');
  assert.strictEqual(clientNetwork('2001:0db8:0001:0002:bbbb:cccc:dddd:eeee'), first);
  assert.notStrictEqual(clientNetwork('2001:db8:1:3::1'), first);
});

test('an unreadable address falls into one shared bucket', () => {
  for (const header of [undefined, '', 'nonsense', '999.1.1.1']) {
    assert.strictEqual(clientNetwork(header), 'unknown');
  }
});
