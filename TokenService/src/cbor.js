'use strict';

/** Decodes the small part of CBOR that App Attest uses. Rejects anything else. */
function decodeCbor(buffer) {
  const reader = { buffer, offset: 0, depth: 0 };
  return readValue(reader);
}

function need(reader, count) {
  if (count < 0 || reader.offset + count > reader.buffer.length) {
    throw new Error('Truncated CBOR');
  }
}

function readLength(reader, info) {
  if (info < 24) return info;
  const widths = { 24: 1, 25: 2, 26: 4 };
  const width = widths[info];
  if (!width) throw new Error('Unsupported CBOR length');
  need(reader, width);
  const value = reader.buffer.readUIntBE(reader.offset, width);
  reader.offset += width;
  return value;
}

function readBytes(reader, length) {
  need(reader, length);
  const value = reader.buffer.subarray(reader.offset, reader.offset + length);
  reader.offset += length;
  return value;
}

function readValue(reader) {
  if (++reader.depth > 8) throw new Error('CBOR nested too deeply');
  need(reader, 1);
  const initial = reader.buffer[reader.offset++];
  const major = initial >> 5;
  const length = readLength(reader, initial & 0x1f);
  let value;

  switch (major) {
    case 0:
      value = length;
      break;
    case 1:
      value = -1 - length;
      break;
    case 2:
      value = Buffer.from(readBytes(reader, length));
      break;
    case 3:
      value = readBytes(reader, length).toString('utf8');
      break;
    case 4:
      need(reader, length);
      value = [];
      for (let index = 0; index < length; index += 1) value.push(readValue(reader));
      break;
    case 5:
      need(reader, length);
      value = Object.create(null);
      for (let index = 0; index < length; index += 1) {
        const key = readValue(reader);
        if (typeof key !== 'string') throw new Error('Unsupported CBOR map key');
        value[key] = readValue(reader);
      }
      break;
    default:
      throw new Error('Unsupported CBOR type');
  }
  reader.depth -= 1;
  return value;
}

module.exports = { decodeCbor };
