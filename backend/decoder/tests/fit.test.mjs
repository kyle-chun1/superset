import assert from 'node:assert/strict'
import { Buffer } from 'node:buffer'
import { test } from 'node:test'
import { RECORD, SESSION, LAP, decodeFit, splitFit } from '../fit.mjs'
import { describeFit } from '../inspect.mjs'
import {
  FILE_ID, SAMPLE, START, events, fitChecksum, fitFile, laps, layout, ordinaryRun, sameRun, samples,
  sessions,
} from './fixtures.mjs'

const only = (bytes, number) => decodeFit(bytes).messages.filter((m) => m.number === number)
const refused = (bytes, code) => assert.throws(() => splitFit(bytes).map(describeFit), { code })
const run = (...records) => fitFile([...FILE_ID, ...records.flat()])

// The counts of placeSamples(), in the order of its description.
function placed(...counts) {
  const names = ['in_one', 'shared_by_rounding', 'ambiguous', 'beside_an_edge', 'outside',
    'without_time', 'within_1_second_of_an_edge']
  return Object.fromEntries(names.map((name, i) => [name, counts[i]]))
}

test('an ordinary run keeps its order, times, scaled values and missing values', () => {
  const found = only(ordinaryRun(), RECORD)
  assert.deepEqual(found.map((m) => m.time - START), [0, 1, 2, 6, 66, 67])
  assert.deepEqual(found.map((m) => m.values.heart_rate), [120, 121, null, 124, 110, 111])
  assert.deepEqual(found.map((m) => m.values.distance), [0, 2.5, 5.1, 15.5, 15.6, 18])
  assert.deepEqual(found.map((m) => m.values.speed), [0, 2.5, 2.6, null, 0.1, 2.4])
  // A true zero stays zero, and only the invalid value becomes missing.
  assert.deepEqual(found.map((m) => m.values.power), [0, 210, null, 220, 90, 200])
  assert.deepEqual(found.map((m) => m.values.altitude), [20, 20.2, 20.4, null, 20.6, 20.8])
})

test('laps, sessions and pauses are read from their own messages', () => {
  const found = only(ordinaryRun(), LAP)
  assert.deepEqual(found.map((m) => m.values.start_time - START), [0, 6])
  assert.deepEqual(found.map((m) => m.values.total_elapsed_time), [6, 61])
  assert.deepEqual(found.map((m) => m.values.total_distance), [15.5, 2.5])
  assert.deepEqual(found.map((m) => m.values.avg_heart_rate), [122, 110])

  const { samples, laps, sessions, pauses } = describeFit(ordinaryRun())
  assert.equal(samples.count, 6)
  assert.deepEqual(samples.times.seconds_between,
    { median: 1, 1: 3, '2-5': 1, '6-60': 1, over_60: 0 })
  assert.equal(laps.count, 2)
  assert.equal(laps.starting_when_previous_ends, 1)
  // Zero to 6 and 6 to 67. Only the sample at the very end lies on an edge.
  assert.deepEqual(laps.samples, placed(5, 0, 0, 1, 0, 0, 5))
  assert.equal(sessions.count, 1)
  assert.deepEqual(pauses,
    { count: 1, timer_events: 4, gaps_over_1_second: 2, gaps_during_a_pause: 1 })
})

test('repeated, backward and missing times are counted and not repaired', () => {
  const bytes = run(samples([START, START + 1, START + 1, 0xffffffff, START, START + 3]
    .map((time) => [time, 100, 0, 0, 0, 0])))
  assert.deepEqual(only(bytes, RECORD).map((m) => m.time && m.time - START), [0, 1, 1, null, 0, 3])
  const { times } = describeFit(bytes).samples
  assert.equal(times.repeated, 1)
  assert.equal(times.backwards, 1)
  assert.equal(times.without_time, 1)
})

// The example in the protocol's description of the compressed header: the last byte of
// the time runs 3B, 3B, 3D, 42, 45, 61.
test('compressed times follow the protocol, with and without a time in the definition', () => {
  const base = 0x3f000000
  const full = layout(0, 20, [[253, 'uint32'], [3, 'uint8']])
  for (const fields of [[[3, 'uint8']], [[253, 'uint32'], [3, 'uint8']]]) {
    const short = layout(1, 20, fields)
    const values = [90]
    const onlyRate = layout(1, 20, [[3, 'uint8']])
    const bytes = fitFile([
      full.definition, short.definition, full.data([base + 0x3b, 90]),
      ...[0x3b, 0x3d, 0x42, 0x45, 0x61].map((time) => onlyRate.compressed(time, values)),
    ])
    const found = only(bytes, RECORD)
    assert.deepEqual(found.map((m) => m.time - base), [0x3b, 0x3b, 0x3d, 0x42, 0x45, 0x61])
    assert.deepEqual(found.map((m) => m.values.heart_rate), [90, 90, 90, 90, 90, 90])
  }
  const short = layout(0, 20, [[3, 'uint8']])
  refused(fitFile([short.definition, short.compressed(1, [90])]), 'fit_malformed')
})

test('big-endian files, negative values, fractions and lists are read correctly', () => {
  const kind = layout(1, 20,
    [[253, 'uint32'], [13, 'sint8'], [9, 'sint16'], [114, 'float32'], [6, 'uint16'], [73, 'uint32']],
    { big: true })
  const [sample] = only(run(kind.definition, kind.data([START, -5, -250, 1.5, 3000, 3123])), RECORD)
  assert.deepEqual(sample.values, {
    timestamp: START, temperature: -5, grade: -2.5, grit: 1.5, speed: 3, enhanced_speed: 3.123,
  })
  const zones = layout(1, 19, [[57, 'uint32', 3]])
  const [lap] = only(run(zones.definition, zones.data([[1000, 0xffffffff, 2500]])), LAP)
  assert.deepEqual(lap.values.time_in_hr_zone, [1, null, 2.5])
})

test('a field that is not in the file is distinct from one without a value', () => {
  const bytes = run(
    samples([[START, 100]], [[253, 'uint32'], [3, 'uint8']]),
    samples([[START + 1, 0xffff]], [[253, 'uint32'], [7, 'uint16']]),
  )
  const [first, second] = only(bytes, RECORD)
  assert.equal('power' in first.values, false)
  assert.equal(second.values.power, null)
  const { fields } = describeFit(bytes).samples
  assert.deepEqual([fields.power.marked_invalid, fields.power.not_present], [1, 1])
  assert.deepEqual([fields.heart_rate.with_value, fields.heart_rate.not_present], [1, 1])
})

test('recordings without laps, with several sessions and without samples are valid', () => {
  const rows = [0, 1, 10, 11].map((s) => [START + s, 100, 0, 0, 0, 0])
  const bytes = run(samples(rows), sessions([
    [START + 1, START, 2, 1000], [START + 11, START + 10, 1, 1000],
  ]))
  const report = describeFit(bytes)
  assert.equal(report.laps.count, 0)
  assert.equal(report.sessions.count, 2)
  assert.equal(report.sessions.different_sports, 2)
  assert.deepEqual(report.sessions.samples, placed(2, 0, 0, 2, 0, 0, 4))
  assert.equal(only(bytes, SESSION).length, 2)
  const empty = describeFit(run(events([])))
  assert.equal(empty.samples.count, 0)
  assert.equal(empty.samples.times.seconds_between.median, null)
})

test('unknown messages, unknown fields and developer fields are counted, not named', () => {
  const unknown = layout(1, 65000, [[1, 'uint8']])
  const sample = layout(2, 20, [[253, 'uint32'], [250, 'uint8'], [3, 'uint8']],
    { developer: [[7, 1, 0]] })
  const report = describeFit(run(
    unknown.definition, unknown.data([5]), unknown.data([6]),
    sample.definition, sample.data([START, 9, 100], Buffer.from([1])),
  ))
  assert.equal(report.unknown_message_types, 1)
  assert.equal(report.unknown_messages, 2)
  assert.equal(report.samples.unknown_fields, 1)
  assert.equal(report.developer_fields.messages_with_values, 1)
  assert.equal(report.samples.fields.heart_rate.with_value, 1)
})

test('files that follow each other are read one by one', () => {
  const parts = splitFit(Buffer.concat([ordinaryRun(), ordinaryRun()]))
  assert.deepEqual(parts.map((part) => describeFit(part).samples.count), [6, 6])
  refused(Buffer.concat([ordinaryRun(), Buffer.from('extra')]), 'fit_malformed')
})

test('the 12-byte header without its own checksum is accepted', () => {
  assert.equal(describeFit(fitFile(FILE_ID, { header: 12 })).is_activity, true)
})

test('damaged files are refused with a fixed code', () => {
  const good = ordinaryRun()
  const changed = (at, value) => {
    const bytes = Buffer.from(good)
    bytes[at] = value
    return bytes
  }
  refused(good.subarray(0, 200), 'fit_truncated')
  refused(good.subarray(0, 8), 'fit_malformed')
  refused(changed(0, 13), 'fit_malformed')
  refused(changed(12, good[12] ^ 1), 'fit_checksum')
  refused(changed(100, good[100] ^ 1), 'fit_checksum')
  assert.equal(fitChecksum(good), 0)

  const kind = layout(1, 20, SAMPLE)
  // Data before its definition, a record cut short, and more fields than there are bytes.
  refused(fitFile([kind.data([START, 1, 1, 1, 1, 1])]), 'fit_malformed')
  refused(fitFile([kind.definition, kind.data([START, 1, 1, 1, 1, 1]).subarray(0, 9)]),
    'fit_malformed')
  const many = Buffer.from(kind.definition)
  many[5] = 255
  refused(fitFile([many, kind.data([START, 1, 1, 1, 1, 1])]), 'fit_malformed')
})

test('a definition with the most fields possible is read', () => {
  const fields = Array.from({ length: 255 }, (_, number) => [number, 'uint8'])
  const kind = layout(1, 65000, fields)
  assert.equal(describeFit(run(kind.definition, kind.data(fields.map(() => 1)))).unknown_messages, 1)
})

test('laps that overlap or leave gaps are described', () => {
  const rows = Array.from({ length: 31 }, (_, s) => [START + s, 100, 0, 0, 0, 0])
  // 0 to 10, 5 to 15 and 25 to 30. The message times are wrong on purpose.
  const report = describeFit(run(samples(rows), laps([
    [START, START, 10000, 0, 1], [START, START + 5, 10000, 0, 1],
    [START, START + 25, 5000, 0, 1],
  ])))
  assert.equal(report.laps.overlapping_previous, 1)
  assert.equal(report.laps.starting_later, 1)
  // One lap: 0-4, 10-14, 25-29. Two laps that share 5 seconds: 5-9, also right beside an
  // edge. No lap: 15, 16, 24, 30 beside an edge and 17-23 elsewhere.
  // Edges are 0, 5, 10, 15, 25 and 30, each with its neighbours.
  assert.deepEqual(report.laps.samples, placed(15, 0, 5, 4, 7, 0, 16))
})

// Found by the owner's check of real files: the message time was used as the end, so all
// samples but one were reported outside every lap and session.
test('laps and sessions are placed the same way in both orders of writing', () => {
  // The FIT clock starts at the end of 1989.
  assert.equal(new Date((START + 631065600) * 1000).toISOString(), '2030-01-05T00:00:00.000Z')
  const [first, last] = [true, false].map((summariesFirst) =>
    describeFit(sameRun({ summariesFirst })))
  for (const report of [first, last]) {
    assert.equal(report.samples.count, 20)
    // 0-4 in the first lap, 6-9 in the second, 30-38 in the third. 5 in two, 39 in none.
    // Within a second of an edge: 0, 1, 4, 5, 6, 30, 31, 38 and 39.
    assert.deepEqual(report.laps.samples, placed(18, 1, 0, 1, 0, 0, 9))
    assert.deepEqual(report.sessions.samples,
      placed(19, 0, 0, 1, 0, 0, 6))
    assert.equal(report.laps.starting_when_previous_ends, 2)
    assert.equal(report.laps.not_inside_one_session, 0)
    assert.deepEqual(report.pauses,
      { count: 1, timer_events: 4, gaps_over_1_second: 1, gaps_during_a_pause: 1 })
  }
  assert.deepEqual([first.summaries_first, last.summaries_first], [true, false])
  assert.deepEqual(first.laps.message_time_agrees_with,
    { calculated_end: 0, own_start: 1, first_sample: 3 })
  assert.deepEqual(last.laps.message_time_agrees_with,
    { calculated_end: 3, own_start: 0, first_sample: 0 })
  assert.deepEqual(first.sessions.message_time_agrees_with,
    { calculated_end: 0, own_start: 1, first_sample: 2 })
})

test('a lap whose start is a list has no boundary', () => {
  const kind = layout(2, 19, [[2, 'uint32', 2], [7, 'uint32']])
  const report = describeFit(run(samples([[START, 100, 0, 0, 0, 0]]), kind.definition,
    kind.data([[START, START], 5000])))
  assert.equal(report.laps.without_start_or_elapsed_time, 1)
})

test('a lap without an elapsed time has no end, and none is guessed', () => {
  const report = describeFit(run(samples([[START, 100, 0, 0, 0, 0], [START + 5, 100, 0, 0, 0, 0]]),
    laps([[START + 9, START, 0xffffffff, 0, 1], [START + 9, 0xffffffff, 9000, 0, 1]])))
  assert.equal(report.laps.count, 2)
  assert.equal(report.laps.without_start_or_elapsed_time, 2)
  assert.deepEqual(report.laps.samples, placed(0, 0, 0, 0, 2, 0, 0))
})

test('a lap that runs across two sessions is noticed', () => {
  const report = describeFit(run(
    sessions([[START, START, 1, 10000], [START, START + 10, 2, 10000]]),
    laps([[START, START, 15000, 0, 1], [START, START + 15, 5000, 0, 1]]),
  ))
  assert.equal(report.laps.not_inside_one_session, 1)
  assert.equal(report.summaries_first, null)
})
