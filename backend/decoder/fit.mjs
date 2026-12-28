// Turns the bytes of a FIT file into messages with named values. The parser checks the
// structure and checksums and hands over each field as stored. Invalid values, scale and
// offset are applied here, once, from the table in profile.json.
import { Buffer } from 'node:buffer'
import { readFileSync } from 'node:fs'
import FitParser from 'fit-file-parser'
import { Refused } from './zip.mjs'

const json = (name) => JSON.parse(readFileSync(`${import.meta.dirname}/${name}`, 'utf8'))
export const PROFILE = json('profile.json')
export const PARSER = json('node_modules/fit-file-parser/package.json').version

export const [FILE_ID, SESSION, LAP, RECORD, EVENT] = [0, 18, 19, 20, 21]
export const TIMESTAMP = 253

// Base types by number: name, size in bytes, how to read one value, and the value that
// means "no measurement".
const integer = (name, size, method, invalid) => ({
  name, size, invalid: (value) => value === invalid,
  read: (bytes, at, little) => bytes[`read${method}${size === 1 ? '' : little ? 'LE' : 'BE'}`](at),
})
const real = (name, size, method) => ({
  name, size, invalid: (value) => !Number.isFinite(value),
  read: (bytes, at, little) => bytes[`read${method}${little ? 'LE' : 'BE'}`](at),
})
export const BASE_TYPES = {
  0x00: integer('enum', 1, 'UInt8', 0xff),
  0x01: integer('sint8', 1, 'Int8', 0x7f),
  0x02: integer('uint8', 1, 'UInt8', 0xff),
  0x83: integer('sint16', 2, 'Int16', 0x7fff),
  0x84: integer('uint16', 2, 'UInt16', 0xffff),
  0x85: integer('sint32', 4, 'Int32', 0x7fffffff),
  0x86: integer('uint32', 4, 'UInt32', 0xffffffff),
  0x07: { name: 'string', size: 1 },
  0x88: real('float32', 4, 'Float'),
  0x89: real('float64', 8, 'Double'),
  0x0a: integer('uint8z', 1, 'UInt8', 0),
  0x8b: integer('uint16z', 2, 'UInt16', 0),
  0x8c: integer('uint32z', 4, 'UInt32', 0),
  0x0d: integer('byte', 1, 'UInt8', 0xff),
  0x8e: integer('sint64', 8, 'BigInt64', 0x7fffffffffffffffn),
  0x8f: integer('uint64', 8, 'BigUInt64', 0xffffffffffffffffn),
  0x90: integer('uint64z', 8, 'BigUInt64', 0n),
}

// A number, an array, or null when the device recorded no value. Text is never decoded:
// `undefined` says that the field cannot be read as a number.
export function decodeValue(field, little, scale = 1, offset = 0) {
  const type = BASE_TYPES[field.base_type]
  const bytes = Buffer.from(field.raw_value)
  if (!type?.read || bytes.length === 0 || bytes.length % type.size !== 0) return undefined
  const values = []
  for (let at = 0; at < bytes.length; at += type.size) {
    const value = type.read(bytes, at, little)
    if (type.invalid(value)) values.push(null)
    // The same as value / scale - offset, but without its rounding error.
    else values.push(typeof value === 'bigint' ? value : (value - offset * scale) / scale)
  }
  if (values.every((value) => value === null)) return null
  return values.length === 1 ? values[0] : values
}

function parse(bytes) {
  let failure
  let result
  try {
    new FitParser({
      force: false, strict: true, mode: 'list', includeRawMessages: true, rawMessagesOnly: true,
    }).parse(bytes, (error, data) => {
      failure = error
      result = data
    })
  } catch (error) {
    failure = error
  }
  // The parser's own message can quote file content, so only its kind is kept.
  if (failure) throw new Refused(/CRC/.test(String(failure)) ? 'fit_checksum' : 'fit_malformed')
  return result
}

// Several FIT files may follow each other in one file. The parser wants them separately.
export function splitFit(bytes) {
  const parts = []
  let at = 0
  while (at < bytes.length) {
    const header = bytes[at]
    if ((header !== 12 && header !== 14) || bytes.toString('latin1', at + 8, at + 12) !== '.FIT') {
      throw new Refused('fit_malformed')
    }
    const end = at + header + bytes.readUInt32LE(at + 4) + 2
    if (end > bytes.length) throw new Refused('fit_truncated')
    parts.push(bytes.subarray(at, end))
    at = end
  }
  return parts
}

// Every message in file order: { number, time, values, little, fields, developer }.
// `time` is in seconds on the device's clock, or null when there is none.
export function decodeFit(bytes) {
  const parsed = parse(bytes)
  const messages = parsed.raw_messages.map((raw) => {
    const known = PROFILE.fields[raw.global_message_number] ?? {}
    const values = {}
    for (const field of raw.fields) {
      const entry = known[field.field_definition_number]
      if (!entry || entry[2] === null) continue
      const value = decodeValue(field, raw.little_endian, entry[2], entry[3])
      if (value !== undefined) values[entry[0]] = value
    }
    const stamp = raw.fields.find((field) => field.field_definition_number === TIMESTAMP)
    const full = stamp ? decodeValue(stamp, raw.little_endian) : null
    return {
      number: raw.global_message_number,
      time: raw.compressed_timestamp ?? full ?? null,
      compressed: raw.compressed_timestamp !== undefined,
      values,
      little: raw.little_endian,
      fields: raw.fields,
      developer: raw.developer_fields,
    }
  })
  return { protocol: parsed.protocolVersion, profile: parsed.profileVersion, messages }
}
