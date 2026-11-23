'use strict';

const crypto = require('node:crypto');
const { decodeCbor } = require('./cbor');

// 1.2.840.113635.100.8.2, the extension that holds the attestation nonce.
const NONCE_OID = Buffer.from('06092a864886f763640802', 'hex');
const AAGUID_PRODUCTION = Buffer.concat([Buffer.from('appattest'), Buffer.alloc(7)]);
const AAGUID_DEVELOPMENT = Buffer.from('appattestdevelop');

function sha256(...parts) {
  const hash = crypto.createHash('sha256');
  parts.forEach((part) => hash.update(part));
  return hash.digest();
}

function equal(left, right) {
  return left.length === right.length && crypto.timingSafeEqual(left, right);
}

function parseAuthData(data, { attested }) {
  if (data.length < 37) throw new Error('Authenticator data too short');
  const parsed = { rpIdHash: data.subarray(0, 32), signCount: data.readUInt32BE(33) };
  if (attested) {
    if (data.length < 55) throw new Error('Attested data too short');
    parsed.aaguid = data.subarray(37, 53);
    const idLength = data.readUInt16BE(53);
    if (data.length < 55 + idLength) throw new Error('Credential ID truncated');
    parsed.credentialId = data.subarray(55, 55 + idLength);
  }
  return parsed;
}

function readDer(buffer, offset) {
  if (offset + 2 > buffer.length) throw new Error('Truncated DER');
  const tag = buffer[offset];
  let length = buffer[offset + 1];
  let start = offset + 2;
  if (length & 0x80) {
    const width = length & 0x7f;
    if (width === 0 || width > 3 || start + width > buffer.length) throw new Error('Bad DER length');
    length = buffer.readUIntBE(start, width);
    start += width;
  }
  if (start + length > buffer.length) throw new Error('Truncated DER');
  return { tag, start, end: start + length };
}

function extractNonce(certificate) {
  const der = certificate.raw;
  const position = der.indexOf(NONCE_OID);
  if (position < 0) throw new Error('Nonce extension missing');

  let value = readDer(der, position + NONCE_OID.length);
  if (value.tag === 0x01) value = readDer(der, value.end); // Optional "critical" flag.
  if (value.tag !== 0x04) throw new Error('Bad nonce extension');
  const sequence = readDer(der, value.start);
  if (sequence.tag !== 0x30) throw new Error('Bad nonce extension');
  const wrapper = readDer(der, sequence.start);
  if (wrapper.tag !== 0xa1) throw new Error('Bad nonce extension');
  const nonce = readDer(der, wrapper.start);
  if (nonce.tag !== 0x04 || nonce.end - nonce.start !== 32) throw new Error('Bad nonce');
  return der.subarray(nonce.start, nonce.end);
}

function assertValid(certificate, now) {
  if (now < new Date(certificate.validFrom) || now > new Date(certificate.validTo)) {
    throw new Error('Certificate outside its validity period');
  }
}

function verifyChain(x5c, rootPem, now) {
  if (!Array.isArray(x5c) || x5c.length !== 2) throw new Error('Unexpected certificate chain');
  const leaf = new crypto.X509Certificate(x5c[0]);
  const intermediate = new crypto.X509Certificate(x5c[1]);
  const root = new crypto.X509Certificate(rootPem);

  [leaf, intermediate, root].forEach((certificate) => assertValid(certificate, now));
  if (!intermediate.ca || !root.ca) throw new Error('Issuer is not a CA');
  if (leaf.issuer !== intermediate.subject || intermediate.issuer !== root.subject) {
    throw new Error('Certificate chain is out of order');
  }
  if (!leaf.verify(intermediate.publicKey) || !intermediate.verify(root.publicKey)) {
    throw new Error('Certificate signature is invalid');
  }
  return leaf;
}

/**
 * Follows Apple's attestation steps and returns the device's public key.
 * https://developer.apple.com/documentation/devicecheck/validating-apps-that-connect-to-your-server
 */
function verifyAttestation({
  attestation, keyId, challenge, appId, rootPem, now = new Date(), allowDevelopment = false
}) {
  const decoded = decodeCbor(attestation);
  if (decoded.fmt !== 'apple-appattest' || !decoded.attStmt || !Buffer.isBuffer(decoded.authData)) {
    throw new Error('Unexpected attestation format');
  }

  const leaf = verifyChain(decoded.attStmt.x5c, rootPem, now);

  const nonce = sha256(decoded.authData, sha256(Buffer.from(challenge, 'utf8')));
  if (!equal(extractNonce(leaf), nonce)) throw new Error('Nonce mismatch');

  const spki = leaf.publicKey.export({ type: 'spki', format: 'der' });
  const point = spki.subarray(spki.length - 65);
  if (point[0] !== 0x04) throw new Error('Unexpected public key format');
  const keyIdBytes = Buffer.from(keyId, 'base64');
  if (!equal(sha256(point), keyIdBytes)) throw new Error('Key ID mismatch');

  const auth = parseAuthData(decoded.authData, { attested: true });
  if (!equal(Buffer.from(auth.rpIdHash), sha256(appId))) throw new Error('App ID mismatch');
  if (auth.signCount !== 0) throw new Error('Counter must start at zero');

  const allowed = allowDevelopment ? [AAGUID_PRODUCTION, AAGUID_DEVELOPMENT] : [AAGUID_PRODUCTION];
  if (!allowed.some((aaguid) => equal(Buffer.from(auth.aaguid), aaguid))) {
    throw new Error('Wrong App Attest environment');
  }
  if (!equal(Buffer.from(auth.credentialId), keyIdBytes)) throw new Error('Credential ID mismatch');

  return { publicKey: spki.toString('base64') };
}

/** Verifies one signed request and returns its new counter. */
function verifyAssertion({ assertion, clientData, publicKey, previousCounter, appId }) {
  const decoded = decodeCbor(assertion);
  if (!Buffer.isBuffer(decoded.signature) || !Buffer.isBuffer(decoded.authenticatorData)) {
    throw new Error('Unexpected assertion format');
  }

  const nonce = sha256(decoded.authenticatorData, sha256(clientData));
  const key = crypto.createPublicKey({
    key: Buffer.from(publicKey, 'base64'), format: 'der', type: 'spki'
  });
  if (!crypto.verify('sha256', nonce, key, decoded.signature)) throw new Error('Bad signature');

  const auth = parseAuthData(decoded.authenticatorData, { attested: false });
  if (!equal(Buffer.from(auth.rpIdHash), sha256(appId))) throw new Error('App ID mismatch');
  if (auth.signCount <= previousCounter) throw new Error('Replayed request');
  return auth.signCount;
}

module.exports = { verifyAttestation, verifyAssertion, sha256 };
