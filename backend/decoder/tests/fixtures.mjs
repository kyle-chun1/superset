// Builds synthetic FIT and ZIP files byte by byte. It uses neither the parser nor any code
// of the decoder, so a mistake there cannot hide in the expected values. Everything here
// is made up. `node tests/fixtures.mjs DIR` writes the files that the R tests use.
import { Buffer } from 'node:buffer'
import { mkdirSync, writeFileSync } from 'node:fs'
import process from 'node:process'
import { pathToFileURL } from 'node:url'
import { crc32, deflateRawSync } from 'node:zlib'

// ---- FIT ----------------------------------------------------------------------------

// 2030-01-05 00:00:00 UTC, counted from the start of 1990 as FIT does.
export const START = 1262736000

// Text that must never appear in any output.
export const MARKER = 'PRIVATE-MARKER'

const u8 = (...values) => Buffer.from(values)
const u16 = (value) => u8(value & 0xff, (value >> 8) & 0xff)
const u32 = (value) => Buffer.concat([u16(value & 0xffff), u16(Math.floor(value / 0x10000) & 0xffff)])

// The checksum of the FIT protocol, one bit at a time: CRC-16 with polynomial 0xA001.
export function fitChecksum(bytes) {
  let crc = 0
  for (const byte of bytes) {
    crc ^= byte
    for (let bit = 0; bit < 8; bit++) crc = crc & 1 ? (crc >> 1) ^ 0xa001 : crc >> 1
  }
  return crc
}

export function fitFile(records, { profile = 21171, header = 14 } = {}) {
  const data = Buffer.concat(records)
  let top = Buffer.concat([u8(header, 0x20), u16(profile), u32(data.length), Buffer.from('.FIT')])
  if (header === 14) top = Buffer.concat([top, u16(fitChecksum(top))])
  const body = Buffer.concat([top, data])
  return Buffer.concat([body, u16(fitChecksum(body))])
}

// Sizes and base type numbers from the table in the protocol's description.
const TYPES = {
  enum: [1, 0x00], sint8: [1, 0x01], uint8: [1, 0x02], sint16: [2, 0x83], uint16: [2, 0x84],
  sint32: [4, 0x85], uint32: [4, 0x86], string: [1, 0x07], byte: [1, 0x0d], float32: [4, 0x88], uint32z: [4, 0x8c],
}

function store(type, value, big) {
  if (type === 'string') return Buffer.from(`${value}\0`)
  if (type === 'float32') {
    const bytes = Buffer.alloc(4)
    if (big) bytes.writeFloatBE(value)
    else bytes.writeFloatLE(value)
    return bytes
  }
  const [size] = TYPES[type]
  let rest = value < 0 ? value + 256 ** size : value
  const bytes = []
  for (let i = 0; i < size; i++) {
    bytes.push(rest % 256)
    rest = Math.floor(rest / 256)
  }
  return Buffer.from(big ? bytes.reverse() : bytes)
}

// Definition and data messages for one local number. `fields` holds [number, type, length
// in elements (default 1)]. `developer` holds [number, size in bytes, source index].
export function layout(local, message, fields, { big = false, developer = [] } = {}) {
  const definition = [
    u8(0x40 | (developer.length ? 0x20 : 0) | local, 0, big ? 1 : 0),
    store('uint16', message, big), u8(fields.length),
    ...fields.map(([number, type, length = 1]) =>
      u8(number, TYPES[type][0] * length, TYPES[type][1])),
  ]
  if (developer.length) {
    definition.push(u8(developer.length), ...developer.map((entry) => u8(...entry)))
  }
  const body = (values) => Buffer.concat(fields.flatMap(([, type], i) =>
    [values[i]].flat().map((value) => store(type, value, big))))
  return {
    definition: Buffer.concat(definition),
    data: (values, extra = Buffer.alloc(0)) => Buffer.concat([u8(local), body(values), extra]),
    // The five lowest bits of the time are in the header.
    compressed: (seconds, values) =>
      Buffer.concat([u8(0x80 | (local << 5) | (seconds & 31)), body(values)]),
  }
}

const fileId = layout(0, 0, [[0, 'enum'], [3, 'uint32z']])
// 305419896 is a made-up serial number.
export const FILE_ID = [fileId.definition, fileId.data([4, 305419896])]

// Time, heart rate, distance in cm, speed in mm/s, power in W, altitude as (m + 500) x 5.
export const SAMPLE = [
  [253, 'uint32'], [3, 'uint8'], [5, 'uint32'], [6, 'uint16'], [7, 'uint16'], [2, 'uint16'],
]
const LAP = [[253, 'uint32'], [2, 'uint32'], [7, 'uint32'], [9, 'uint32'], [15, 'uint8']]
const SESSION = [[253, 'uint32'], [2, 'uint32'], [5, 'enum'], [7, 'uint32']]
const EVENT = [[253, 'uint32'], [0, 'enum'], [1, 'enum']]

const all = (kind, rows) => [kind.definition, ...rows.map((row) => kind.data(row))]
export const samples = (rows, fields = SAMPLE) => all(layout(1, 20, fields), rows)
export const laps = (rows) => all(layout(2, 19, LAP), rows)
export const sessions = (rows) => all(layout(3, 18, SESSION), rows)
export const events = (rows) => all(layout(4, 21, EVENT), rows)

// Six samples, two laps, one session and one pause. The gaps are 1, 1, 4, 60 and 1 seconds.
export function ordinaryRun() {
  return fitFile([
    ...FILE_ID,
    ...events([[START, 0, 0]]),
    ...samples([
      [START, 120, 0, 0, 0, 2600],
      [START + 1, 121, 250, 2500, 210, 2601],
      [START + 2, 0xff, 510, 2600, 0xffff, 2602],
      [START + 6, 124, 1550, 0xffff, 220, 0xffff],
      [START + 66, 110, 1560, 100, 90, 2603],
      [START + 67, 111, 1800, 2400, 200, 2604],
    ]),
    ...events([[START + 7, 0, 4], [START + 65, 0, 0], [START + 67, 0, 4]]),
    ...laps([
      [START + 6, START, 6000, 1550, 122],
      [START + 67, START + 6, 61000, 250, 110],
    ]),
    ...sessions([[START + 67, START, 1, 67000]]),
  ])
}

// The same activity as two kinds of device write it. Both have three laps, two sessions, a
// pause of 20 seconds inside the second lap, and times relative to START as follows:
//   samples   0 to 9 and 30 to 39, one for each second
//   laps      0 to 5.2, 5 to 30, 30 to 39
//   sessions  0 to 30, 30 to 39
// Older devices write a summary when it ends, so its message time is about its end. Newer
// ones write all summaries first, and every one of them has the time of the first sample.
export function sameRun({ summariesFirst }) {
  const spans = { laps: [[0, 5200], [5, 25000], [30, 9000]], sessions: [[0, 30000], [30, 9000]] }
  const written = (start, elapsed) =>
    START + (summariesFirst ? 0 : start + Math.round(elapsed / 1000))
  const lapRows = spans.laps.map(([start, elapsed]) =>
    [written(start, elapsed), START + start, elapsed, 1000, 120])
  const sessionRows = spans.sessions.map(([start, elapsed], i) =>
    [written(start, elapsed), START + start, [1, 2][i], elapsed])
  const seconds = [...Array(10).keys(), ...Array.from({ length: 10 }, (_, i) => 30 + i)]
  const recorded = [
    ...events([[START, 0, 0], [START + 10, 0, 4], [START + 29, 0, 0], [START + 39, 0, 4]]),
    ...samples(seconds.map((s) => [START + s, 120, s * 300, 3000, 200, 2600])),
  ]
  const summaries = [...sessions(sessionRows), ...laps(lapRows)]
  return fitFile([
    ...FILE_ID, ...(summariesFirst ? [...summaries, ...recorded] : [...recorded, ...summaries]),
  ])
}

// Everything that must never leave the decoding process: text, places, devices, people.
export function privateRun() {
  const text = [...Buffer.from(`${MARKER}\0`)]
  const textField = (number) => [number, 'string', text.length]
  const place = layout(1, 20, [[253, 'uint32'], [0, 'sint32'], [1, 'sint32'], [3, 'uint8']],
    { developer: [[0, 2, 0]] })
  const application = layout(10, 207, [[1, 'byte', 16], [3, 'uint8']])
  const describe = layout(5, 206, [[0, 'uint8'], [1, 'uint8'], [2, 'uint8'], textField(3)])
  const person = layout(6, 3, [textField(0), [2, 'uint8']])
  const device = layout(7, 23, [[253, 'uint32'], [3, 'uint32z'], textField(27)])
  const unknown = layout(8, 65000, [textField(9), [10, 'uint32']])
  const workout = layout(9, 26, [textField(8)])
  return fitFile([
    ...FILE_ID,
    application.definition, application.data([Array(16).fill(7), 0]),
    describe.definition, describe.data([0, 0, 0x84, MARKER]),
    person.definition, person.data([MARKER, 41]),
    device.definition, device.data([START, 987654321, MARKER]),
    unknown.definition, unknown.data([MARKER, 77123456]),
    workout.definition, workout.data([MARKER]),
    place.definition,
    place.data([START, 512345678, -112345678, 147], u16(43210)),
    place.data([START + 1, 512345699, -112345699, 148], u16(43211)),
  ])
}

// Every approved field, with values that a test can state itself, among much that must not be
// kept. `change` alters one heart rate, like a file that was edited and downloaded again.
//   Samples: seconds 0, 1, 1, 3, 2, none. The last one has no usable value.
//   Laps:    0 to 2.5 and 2 to 4, so they share half a second
//   Timer:   a start 5 seconds before the first sample, a stop, and an event of a kind that is
//            not kept. An event with a private number follows.
const RECORD_FIELDS = [
  [253, 'uint32'], [3, 'uint8'], [5, 'uint32'], [73, 'uint32'], [6, 'uint16'], [78, 'uint32'],
  [2, 'uint16'], [4, 'uint8'], [53, 'uint8'], [7, 'uint16'], [39, 'uint16'], [41, 'uint16'],
  [85, 'uint16'], [83, 'uint16'], [87, 'uint16'], [29, 'uint32'], [42, 'enum'],
]
const LAP_FIELDS = [
  [2, 'uint32'], [7, 'uint32'], [8, 'uint32'], [9, 'uint32'], [15, 'uint8'], [110, 'uint32'],
  [13, 'uint16'], [17, 'uint8'], [80, 'uint8'], [19, 'uint16'], [21, 'uint16'], [22, 'uint16'],
  [24, 'enum'], [253, 'uint32'], [16, 'uint8'], [111, 'uint32'], [14, 'uint16'], [20, 'uint16'],
  [33, 'uint16'], [11, 'uint16'], [77, 'uint16'], [79, 'uint16'], [118, 'uint16'], [120, 'uint16'],
]
export const SECRET_NUMBER = 512345678
export function fullRun({ change = 0, start = START, extraSessions = 0, tail = [], shift = 0 } = {}) {
  const [n1, n2, n4] = [0xff, 0xffff, 0xffffffff]
  const secret = [[0, 'sint32'], [1, 'sint32'], [134, 'uint32']]
  const kept = [SECRET_NUMBER, -SECRET_NUMBER, SECRET_NUMBER]
  const record = layout(1, 20, [...RECORD_FIELDS, ...secret], { developer: [[3, 4, 0]] })
  const sample = (values) => record.data([...values, ...kept], u32(SECRET_NUMBER))
  const lap = layout(2, 19, [...LAP_FIELDS, [3, 'sint32'], [4, 'sint32']])
  const event = layout(4, 21, [[253, 'uint32'], [0, 'enum'], [1, 'enum'], [3, 'uint32']])
  const text = Buffer.from(`${MARKER}\0`)
  const person = layout(6, 3, [[0, 'string', text.length]])
  const application = layout(10, 207, [[1, 'byte', 16], [3, 'uint8']])
  const describe = layout(5, 206, [[0, 'uint8'], [1, 'uint8'], [2, 'uint8'], [3, 'string', text.length]])
  return fitFile([
    ...FILE_ID,
    person.definition, person.data([MARKER]),
    application.definition, application.data([Array(16).fill(7), 0]),
    // A developer field with the number of the heart rate.
    describe.definition, describe.data([0, 3, 0x86, MARKER]),
    ...sessions(Array(1 + extraSessions).fill([start, start, 1, 4000])),
    lap.definition,
    lap.data([start, 2500, 2400, 730, 121, 2900, 2900, 85, 64, 205, 3, 0, 0, start,
      150, 4100, 4100, 300, 210, 12, 801, 2451, 750, 11000, SECRET_NUMBER, SECRET_NUMBER]),
    lap.data([start + 2, 2000, n4, 0, n1, 3000, n2, 86, n1, n2, n2, 2, 99, start,
      n1, n4, n2, n2, n2, n2, n2, n2, n2, n2, SECRET_NUMBER, SECRET_NUMBER]),
    event.definition,
    event.data([start - 5, 0, 0, SECRET_NUMBER]), event.data([start + 3, 0, 4, SECRET_NUMBER]),
    event.data([start + 3, 0, 3, SECRET_NUMBER]), event.data([start + 3, 9, 1, SECRET_NUMBER]),
    record.definition,
    sample([start, 120 + change, 0, 0, 0, 2600, 2600, 85, 64, 0, 801, 2451, 11000, 750, 220, 0, 1]),
    sample([start + 1, n1, 250, 2500, n2, n4, 2601, 86, n1, 210, n2, n2, n2, n2, n2, 210, 1]),
    // Two forms of the speed that disagree.
    sample([start + 1, 0, 510, 2600, 2601, 2602, 2602, n1, 32, n2, 802, 2452, 11001, 751, 221, 430, 1]),
    sample([start + 3, 254, 4294967294, 4294967294, n2, 0, n2, 0, 0, 65534, 1, 1, 1, 1, 1, 4294967294, 254]),
    sample([start + 2, 124, 1550, n4, 100, 2603, n2, 87, 127, 220, 803, 2453, 11002, 752, 222, 650, 0]),
    sample([n4, n1, n4, n4, n2, n4, n2, n1, n1, n2, n2, n2, n2, n2, n2, n4, n1]),
    ...tail,
  ], { profile: 21186 + shift })
}

// A plausible long run: one sample each second, a lap each 5 minutes, made up by formulas.
export function longRun(seconds) {
  const record = layout(1, 20, RECORD_FIELDS)
  const wave = (i, period, size) => Math.round(size * Math.sin(i / period) + size * Math.sin(i / 7) / 4)
  return fitFile([
    ...FILE_ID, ...sessions([[START, START, 1, (seconds - 1) * 1000]]),
    ...laps(Array.from({ length: Math.ceil(seconds / 300) }, (_, i) =>
      [START, START + i * 300, 300000, 90000, 140 + (i % 9)])),
    ...events([[START, 0, 0], [START + seconds - 1, 0, 4]]),
    record.definition,
    ...Array.from({ length: seconds }, (_, i) => record.data([
      START + i, 145 + wave(i, 200, 12), i * 300 + wave(i, 90, 40) + 60, 3000 + wave(i, 60, 300),
      0xffff, 3000 + wave(i, 400, 150), 0xffff, 86 + wave(i, 50, 2), (i * 64) % 128,
      240 + wave(i, 40, 30), 800 + wave(i, 80, 60), 2450 + wave(i, 70, 90), 11000 + wave(i, 60, 700),
      750 + wave(i, 75, 50), 220 + wave(i, 60, 14), i * 240, 1,
    ])),
  ], { profile: 21186 })
}

// ---- ZIP ----------------------------------------------------------------------------

// Each entry is { name, bytes } plus anything to falsify: `flags`, `method`, `mode` (Unix
// file mode), `size` and `crc` (as declared), `localName`, `extra`, `packed`.
export function zipFile(entries, { count = entries.length, comment = '', gap = 0 } = {}) {
  const front = []
  const directory = []
  let at = 0
  for (const entry of entries) {
    const { bytes = Buffer.alloc(0), flags = 0, method = 8, mode = 0, extra = Buffer.alloc(0) } = entry
    const name = Buffer.from(entry.name, 'latin1')
    const local = Buffer.from(entry.localName ?? entry.name, 'latin1')
    const packed = entry.packed ?? (method === 8 ? deflateRawSync(bytes) : bytes)
    const facts = Buffer.concat([
      u16(flags), u16(method), u32(0), u32(entry.crc ?? crc32(bytes)), u32(packed.length),
      u32(entry.size ?? bytes.length),
    ])
    front.push(u32(0x04034b50), u16(20), facts, u16(local.length), u16(0), local, packed)
    directory.push(
      u32(0x02014b50), u16(0x0314), u16(20), facts, u16(name.length), u16(extra.length), u16(0),
      u16(0), u16(0), u16(0), u16(mode), u32(entry.offset ?? at), name, extra,
    )
    at += 30 + local.length + packed.length
  }
  const middle = Buffer.concat(directory)
  return Buffer.concat([
    ...front, Buffer.alloc(gap), middle,
    u32(0x06054b50), u16(0), u16(0), u16(count), u16(count), u32(middle.length), u32(at + gap),
    u16(comment.length), Buffer.from(comment),
  ])
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const dir = process.argv[2]
  mkdirSync(dir, { recursive: true })
  const run = ordinaryRun()
  const files = {
    'ordinary.zip': zipFile([{ name: '1234567890_ACTIVITY.fit', bytes: run }]),
    'private.zip': zipFile([{ name: `${MARKER}.fit`, bytes: privateRun() }]),
    'truncated.zip': zipFile([{ name: 'a.fit', bytes: run.subarray(0, 200) }]),
    'traversal.zip': zipFile([{ name: `../../${MARKER}`, bytes: run }]),
    // 60,000 samples whose fields need far more memory than the file itself.
    'heavy.zip': zipFile([{
      name: 'a.fit',
      bytes: fitFile([...FILE_ID, ...samples(
        Array.from({ length: 60000 }, (_, i) => [START + i, ...Array(40).fill(1)]),
        [[253, 'uint32'], ...Array.from({ length: 40 }, (_, i) => [100 + i, 'uint8'])],
      )]),
    }]),
  }
  const zipped = {
    'a.zip': fullRun(), 'b.zip': fullRun({ change: 5 }), 'device_time.zip': fullRun({ start: 1000 }),
    'two_sessions.zip': fullRun({ extraSessions: 1 }),
    'mixed_clocks.zip': fullRun({ tail: samples([[1000, 100, 0, 0, 0, 2600]]) }),
    'other_parts.zip': fullRun({
      tail: [101, 78, 225].flatMap((number) => {
        const other = layout(7, number, [[0, 'uint16']])
        return [other.definition, other.data([12345])]
      }),
    }),
    'laps_only.zip': fitFile([...FILE_ID, ...laps([[START, START, 6000, 1550, 122]])]),
    'long.zip': longRun(5000),
    'empty.zip': fitFile(FILE_ID),
    'settings.zip': fitFile([fileId.definition, fileId.data([2, 1]), ...samples([[START, 1, 0, 0, 0, 0]])]),
  }
  for (const [name, bytes] of Object.entries(zipped)) files[name] = zipFile([{ name: 'a.fit', bytes }])
  files['two_recordings.zip'] = zipFile([
    { name: 'a.fit', bytes: fullRun() }, { name: 'b.fit', bytes: fullRun({ change: 5 }) },
  ])
  for (const [name, bytes] of Object.entries(files)) writeFileSync(`${dir}/${name}`, bytes)
}
