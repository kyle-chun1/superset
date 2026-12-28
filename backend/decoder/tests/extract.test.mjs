import assert from 'node:assert/strict'
import { Buffer } from 'node:buffer'
import { readFileSync, rmSync, mkdtempSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { URL } from 'node:url'
import { extractFit } from '../extract.mjs'
import { extractFile } from '../inspect.mjs'
import {
  FILE_ID, MARKER, SECRET_NUMBER, START, fitFile, fullRun, laps, layout, privateRun, samples, sessions,
  zipFile,
} from './fixtures.mjs'

const policy = JSON.parse(readFileSync(
  new URL('../../definitions/storage-policy/fit/1/original_file.json', import.meta.url), 'utf8',
))
const run = (...records) => fitFile([...FILE_ID, ...records.flat()])
const take = (...records) => extractFit(run(...records), policy).blocks
const refused = (bytes, code, limits) =>
  assert.throws(() => extractFit(bytes, policy, limits), { code })

// The list that the owner approved: number, type, scale and offset. Written here by hand from
// the approval and the FIT profile, and not taken from the policy.
const APPROVED = {
  samples: {
    timestamp: [253, 'uint32', 1, 0], heart_rate: [3, 'uint8', 1, 0],
    distance: [5, 'uint32', 100, 0], enhanced_speed: [73, 'uint32', 1000, 0],
    speed: [6, 'uint16', 1000, 0], enhanced_altitude: [78, 'uint32', 5, 500],
    altitude: [2, 'uint16', 5, 500], cadence: [4, 'uint8', 1, 0],
    fractional_cadence: [53, 'uint8', 128, 0], power: [7, 'uint16', 1, 0],
    vertical_oscillation: [39, 'uint16', 10, 0], stance_time: [41, 'uint16', 10, 0],
    step_length: [85, 'uint16', 10, 0], vertical_ratio: [83, 'uint16', 100, 0],
    cycle_length16: [87, 'uint16', 100, 0], accumulated_power: [29, 'uint32', 1, 0],
    activity_type: [42, 'enum'],
  },
  laps: {
    start_time: [2, 'uint32', 1, 0], total_elapsed_time: [7, 'uint32', 1000, 0],
    total_timer_time: [8, 'uint32', 1000, 0], total_distance: [9, 'uint32', 100, 0],
    avg_heart_rate: [15, 'uint8', 1, 0], enhanced_avg_speed: [110, 'uint32', 1000, 0],
    avg_speed: [13, 'uint16', 1000, 0], avg_cadence: [17, 'uint8', 1, 0],
    avg_fractional_cadence: [80, 'uint8', 128, 0], avg_power: [19, 'uint16', 1, 0],
    total_ascent: [21, 'uint16', 1, 0], total_descent: [22, 'uint16', 1, 0],
    lap_trigger: [24, 'enum'], timestamp: [253, 'uint32', 1, 0],
    max_heart_rate: [16, 'uint8', 1, 0], enhanced_max_speed: [111, 'uint32', 1000, 0],
    max_speed: [14, 'uint16', 1000, 0], max_power: [20, 'uint16', 1, 0],
    normalized_power: [33, 'uint16', 1, 0], total_calories: [11, 'uint16', 1, 0],
    avg_vertical_oscillation: [77, 'uint16', 10, 0], avg_stance_time: [79, 'uint16', 10, 0],
    avg_vertical_ratio: [118, 'uint16', 100, 0], avg_step_length: [120, 'uint16', 10, 0],
  },
  timer_events: { timestamp: [253, 'uint32', 1, 0], event: [0, 'enum'], event_type: [1, 'enum'] },
}

test('the policy is exactly the approved list', () => {
  const listed = Object.fromEntries(Object.entries(policy.blocks).map(([kind, { fields }]) =>
    [kind, Object.fromEntries(Object.entries(fields).map(([name, { number, type, scale, offset }]) =>
      [name, type === 'enum' ? [number, type] : [number, type, scale, offset]]))]))
  assert.deepEqual(listed, APPROVED)
  assert.deepEqual(Object.values(listed).map((fields) => Object.keys(fields).length), [17, 24, 3])
  assert.deepEqual(Object.values(policy.blocks).map(({ message }) => message), [20, 19, 21])
  assert.deepEqual(policy.blocks.timer_events.only, { event: [0], event_type: [0, 1, 4, 8, 9] })
  for (const { fields } of Object.values(policy.blocks)) {
    for (const spec of Object.values(fields)) {
      assert.equal('unit' in spec, spec.type !== 'enum')
    }
  }
})

test('every approved field is taken as encoded, and nothing else', () => {
  const { blocks, ...about } = extractFit(fullRun(), policy)
  assert.deepEqual(about, {
    protocol: '2.0', profile: '21.186', field_table: '21.171', sessions: 1,
    unsupported: ['developer_fields', 'timer_events'], unlisted_fields: about.unlisted_fields,
  })
  assert.ok(about.unlisted_fields > 0)
  for (const [kind, fields] of Object.entries(APPROVED)) {
    assert.deepEqual(Object.keys(blocks[kind].fields).sort(), Object.keys(fields).sort())
  }
  const { fields } = blocks.samples
  assert.equal(blocks.samples.rows, 6)
  assert.deepEqual(fields.timestamp.values,
    [START, START + 1, START + 1, START + 3, START + 2, null])
  // Zero and the largest value are values. The highest number of the type is not.
  assert.deepEqual(fields.heart_rate, { values: [120, null, 0, 254, 124, null], invalid: [[2, 1], [6, 1]] })
  assert.deepEqual(fields.accumulated_power.values, [0, 210, 430, 4294967294, 650, null])
  assert.deepEqual(fields.vertical_ratio.values, [750, null, 751, 1, 752, null])
  assert.deepEqual(fields.step_length.values, [11000, null, 11001, 1, 11002, null])
  assert.deepEqual(fields.activity_type.values, [1, 1, 1, 254, 0, null])
  assert.deepEqual(blocks.laps.fields.max_heart_rate.values, [150, null])
  assert.deepEqual(blocks.laps.fields.avg_step_length.values, [11000, null])
  assert.deepEqual(blocks.timer_events, {
    rows: 2, fields: {
      timestamp: { values: [START - 5, START + 3] }, event: { values: [0, 0] },
      event_type: { values: [0, 4] },
    },
  })
})

test('neither text nor numbers from outside the list are returned', () => {
  for (const bytes of [fullRun(), privateRun()]) {
    const text = JSON.stringify(extractFit(bytes, policy))
    for (const secret of [MARKER, String(SECRET_NUMBER), '512345', '305419896', '987654321']) {
      assert.ok(!text.includes(secret), secret)
    }
  }
})

test('the reasons for a missing value stay apart', () => {
  const time = [253, 'uint32']
  const { samples: block } = take(
    samples([[START, 0xff]], [time, [3, 'uint8']]),
    samples([[START + 1]], [time]),
    samples([[START + 2, 100]], [time, [3, 'uint16']]),
    samples([[START + 3, 100, 101]], [time, [3, 'uint8'], [3, 'uint8']]),
    samples([[START + 4, [100, 101]]], [time, [3, 'uint8', 2]]),
    samples([[START + 5, 0]], [time, [3, 'uint8']]),
  )
  assert.deepEqual(block.fields.heart_rate, {
    values: [null, null, null, null, null, 0],
    invalid: [[1, 1]], absent: [[2, 1]], wrong_type: [[3, 1]], unreadable: [[4, 2]],
  })
  assert.deepEqual(block.fields.power, { absent: [[1, 6]] })
})

test('both byte orders give the same numbers', () => {
  const fields = [[253, 'uint32'], [5, 'uint32'], [6, 'uint16'], [41, 'uint16']]
  const row = [START, 0x01020304, 0x0102, 0xfffe]
  const [little, big] = [false, true].map((order) => {
    const kind = layout(1, 20, fields, { big: order })
    return take(kind.definition, kind.data(row))
  })
  assert.deepEqual(little, big)
  assert.deepEqual(big.samples.fields.distance.values, [16909060])
  assert.deepEqual(big.samples.fields.stance_time.values, [65534])
})

test('a time from a compressed header is marked as rebuilt', () => {
  const kind = layout(2, 20, [[3, 'uint8']])
  // START is a multiple of 32, so the five bits turn over after 31.
  assert.equal(START % 32, 0)
  const { samples: block } = take(
    samples([[START + 30, 100]], [[253, 'uint32'], [3, 'uint8']]),
    kind.definition, kind.compressed(31, [101]), kind.compressed(1, [102]),
  )
  assert.deepEqual(block.fields.timestamp,
    { values: [START + 30, START + 31, START + 33], rebuilt: [[2, 2]] })
})

test('a developer field with an approved number is not taken', () => {
  const kind = layout(1, 20, [[253, 'uint32']], { developer: [[3, 1, 0]] })
  const { blocks, unsupported } = extractFit(run(kind.definition,
    kind.data([START], Buffer.from([77]))), policy)
  assert.deepEqual(blocks.samples.fields.heart_rate, { absent: [[1, 1]] })
  assert.deepEqual(unsupported, ['developer_fields'])
})

test('an event whose kind cannot be read is reported and not taken', () => {
  const take = (type, value) => {
    const kind = layout(4, 21, [[253, 'uint32'], [0, type], [1, 'enum']])
    const bytes = run(laps([[START, START, 1000, 0, 1]]), kind.definition,
      kind.data([START, value, 0]))
    const { blocks, unsupported } = extractFit(bytes, policy)
    return [blocks.timer_events.rows, unsupported]
  }
  assert.deepEqual(take('uint8', 0), [0, ['timer_events']])
  assert.deepEqual(take('enum', 0xff), [0, ['timer_events']])
  assert.deepEqual(take('enum', 9), [0, []])
  assert.deepEqual(take('enum', 0), [1, []])
})

test('structures that are not supported are refused or named', () => {
  refused(fullRun({ extraSessions: 1 }), 'several_sessions')
  refused(fitFile(FILE_ID), 'empty_recording')
  refused(fitFile(samples([[START, 1, 0, 0, 0, 0]])), 'not_an_activity')
  refused(fullRun(), 'too_many_rows', { samples: 5, laps: 9, timer_events: 9 })
  const others = [101, 78, 225].map((number) => {
    const kind = layout(7, number, [[0, 'uint16']])
    return [kind.definition, kind.data([12345])]
  })
  const one = laps([[START, START, 1000, 0, 1]])
  const found = extractFit(run(one, others.flat()), policy)
  assert.deepEqual(found.unsupported,
    ['swimming_lengths', 'heart_rate_variability', 'strength_sets'])
  assert.ok(!JSON.stringify(found).includes('12345'))
  // Laps without samples are kept, and no sample is made up.
  assert.equal(found.blocks.samples.rows, 0)
  assert.equal(found.blocks.laps.rows, 1)
  assert.equal(extractFit(run(sessions([[START, START, 1, 1]]), one), policy).sessions, 1)
})

test('one download gives one recording or a reason', () => {
  const dir = mkdtempSync(join(tmpdir(), 'superset-test-'))
  const extract = (bytes) => {
    const file = join(dir, 'file')
    writeFileSync(file, bytes)
    return extractFile(file, policy)
  }
  try {
    const entry = { name: 'a.fit', bytes: fullRun() }
    assert.deepEqual(extract(zipFile([entry])), extract(fullRun()))
    assert.equal(extract(zipFile([entry])).recording.blocks.samples.rows, 6)
    const reasons = [
      [zipFile([entry, { ...entry, name: 'b.fit' }]), 'several_recordings'],
      [Buffer.concat([fullRun(), fullRun()]), 'several_recordings'],
      [zipFile([{ name: 'a.gpx', bytes: Buffer.from('<gpx/>') }]), 'no_recording'],
      [Buffer.from('<gpx/>'), 'no_recording'],
      [Buffer.from('{}'), 'no_recording'],
    ]
    for (const [bytes, error] of reasons) {
      const result = extract(bytes)
      assert.equal(result.error, error)
      assert.ok(!('recording' in result))
    }
  } finally {
    rmSync(dir, { recursive: true })
  }
})
