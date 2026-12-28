// Describes one downloaded file without revealing what was recorded: counts, sizes, known
// names and units. It never outputs a measurement, a time, a name from the file or an
// identifier.
import { Buffer } from 'node:buffer'
import { closeSync, fstatSync, openSync, readFileSync, readSync } from 'node:fs'
import {
  BASE_TYPES, EVENT, FILE_ID, LAP, PARSER, PROFILE, RECORD, SESSION, decodeFit, splitFit,
} from './fit.mjs'
import { extractFit } from './extract.mjs'
import { Refused, listEntries, readEntry } from './zip.mjs'

const MIB = 1024 * 1024
// The approved limits, and a lower one for a single file: the parser holds that file in
// memory and may use 512 MiB in total.
export const LIMITS = {
  packedBytes: 50 * MIB, entries: 32, entryBytes: 32 * MIB, totalBytes: 200 * MIB,
}

// ---- File formats -----------------------------------------------------------------

export function detectFormat(bytes) {
  if (bytes.length === 0) return 'empty'
  if (['PK\x03\x04', 'PK\x05\x06'].includes(bytes.toString('latin1', 0, 4))) return 'zip'
  if (bytes.toString('latin1', 8, 12) === '.FIT') return 'fit'
  if (bytes[0] === 0x1f && bytes[1] === 0x8b) return 'gzip'
  const start = bytes.toString('latin1', 0, 4096)
  if (/^(\xef\xbb\xbf)?\s*</.test(start)) {
    if (/<gpx[\s>]/.test(start)) return 'gpx'
    return /<TrainingCenterDatabase[\s>]/.test(start) ? 'tcx' : 'other_xml'
  }
  return /^\s*[[{]/.test(start) ? 'json' : 'unsupported'
}

// ---- What a recording contains -----------------------------------------------------

const count = (items, test) => items.reduce((n, item) => n + (test(item) ? 1 : 0), 0)
const has = (value) => value !== null && value !== undefined

// Fields that must never be kept, by message number. '*' is the whole message.
const LOCATION = {
  [RECORD]: [0, 1], [LAP]: [3, 4, 5, 6, 27, 28, 29, 30],
  [SESSION]: [3, 4, 29, 30, 31, 32, 38, 39], 160: '*',
}
const DEVICE = { [FILE_ID]: [3], 23: '*', 22: '*', 147: '*' }
const PERSON = { 3: '*', 4: '*', 7: '*', 8: '*', 9: '*', 10: '*', 79: '*' }
const WORKOUT = { 26: '*', 27: '*', 158: '*' }

function holds(messages, fields) {
  return messages.some((message) => {
    const wanted = fields[message.number]
    return wanted !== undefined && message.fields.some((field) =>
      (wanted === '*' || wanted.includes(field.field_definition_number)) &&
      field.raw_value.some((byte) => byte !== 0xff))
  })
}

// Text could be a name or a note. Descriptions of developer fields are counted apart.
const holdsText = (messages) => messages.some((message) => message.number !== 206 &&
  message.fields.some((field) => field.base_type === 0x07 && field.raw_value[0] > 0))

function describeFields(messages, number) {
  const known = PROFILE.fields[number]
  const seen = {}
  const other = new Set()
  for (const message of messages) {
    for (const field of message.fields) {
      const id = field.field_definition_number
      if (LOCATION[number]?.includes(id)) continue
      const entry = known[id]
      if (!entry) {
        other.add(id)
        continue
      }
      const [name, expected, scale, , unit] = entry
      const row = (seen[name] ??= {
        unit, stored_as: new Set(), with_value: 0, marked_invalid: 0, unreadable: 0,
        expected_type: true,
      })
      const type = BASE_TYPES[field.base_type]?.name ?? 'unknown'
      row.stored_as.add(type)
      if (type !== expected) row.expected_type = false
      const value = scale === null ? undefined : message.values[name]
      if (value === undefined) row.unreadable += 1
      else if (value === null) row.marked_invalid += 1
      else row.with_value += 1
    }
  }
  for (const row of Object.values(seen)) {
    row.stored_as = [...row.stored_as].sort()
    // Messages of this kind whose definition does not include the field at all.
    row.not_present = messages.length - row.with_value - row.marked_invalid - row.unreadable
  }
  return { fields: seen, unknown_fields: other.size }
}

function describeTimes(messages) {
  const times = messages.map((message) => message.time).filter(has)
  const steps = times.slice(1).map((time, i) => time - times[i])
  const sorted = [...steps].sort((a, b) => a - b)
  const between = (low, high) => count(steps, (step) => step >= low && step <= high)
  return {
    with_time: times.length,
    without_time: messages.length - times.length,
    from_compressed_header: count(messages, (message) => message.compressed),
    // Below this value a FIT time counts from when the device was switched on.
    relative_to_device_start: count(times, (time) => time < 0x10000000),
    repeated: between(0, 0),
    backwards: count(steps, (step) => step < 0),
    seconds_between: {
      median: sorted.length ? sorted[Math.floor(sorted.length / 2)] : null,
      1: between(1, 1), '2-5': between(2, 5), '6-60': between(6, 60),
      over_60: between(61, Infinity),
    },
  }
}

// Garmin defines the time span of a lap or session as its start plus its elapsed time. The
// time of the message is only when it was written: about the end in files that write
// summaries last, and about the start of the recording in files that write them first. It is
// therefore never used as a boundary, not even when the elapsed time is missing.
const spans = (messages) => messages
  .filter(({ values }) => [values.start_time, values.total_elapsed_time].every(Number.isFinite))
  .map(({ values }) => ({
    start: values.start_time, end: values.start_time + values.total_elapsed_time,
  }))

// Starts are whole seconds but elapsed times are not, so a boundary is known to 1 second.
const near = (a, b) => Math.abs(a - b) <= 1

// Where the samples lie. A span includes its start and not its end. Each sample is counted once:
//   in_one              inside exactly one span, which is certain
//   shared_by_rounding  inside several that share no more than a second
//   ambiguous           inside several that share more, however near an edge is
//   beside_an_edge      inside none, but within a second of a start or end
//   outside             anywhere else
//   without_time
// `within_1_second_of_an_edge` is counted beside them, whatever the sample's place.
function placeSamples(samples, parts) {
  const found = {
    in_one: 0, shared_by_rounding: 0, ambiguous: 0, beside_an_edge: 0, outside: 0,
    without_time: 0, within_1_second_of_an_edge: 0,
  }
  for (const { time } of samples) {
    if (!has(time)) {
      found.without_time += 1
      continue
    }
    const inside = parts.filter(({ start, end }) => time >= start && time < end)
    const atEdge = parts.some(({ start, end }) => near(time, start) || near(time, end))
    if (atEdge) found.within_1_second_of_an_edge += 1
    if (inside.length === 1) found.in_one += 1
    else if (inside.length > 1) {
      const material = inside.some((one, i) => inside.slice(i + 1).some((other) =>
        Math.min(one.end, other.end) - Math.max(one.start, other.start) > 1))
      found[material ? 'ambiguous' : 'shared_by_rounding'] += 1
    } else found[atEdge ? 'beside_an_edge' : 'outside'] += 1
  }
  return found
}

// What the time of each summary message agrees with. Counts can overlap.
function describeWriting(summaries, samples) {
  const first = samples.find(({ time }) => has(time))?.time
  const agrees = (test) => count(summaries, ({ time, values }) => has(time) && test(time, values))
  return {
    calculated_end: agrees((time, v) =>
      has(v.start_time) && has(v.total_elapsed_time) &&
      near(time, v.start_time + v.total_elapsed_time)),
    own_start: agrees((time, v) => has(v.start_time) && near(time, v.start_time)),
    first_sample: agrees((time) => has(first) && near(time, first)),
  }
}

function describeLaps(laps, samples, sessions) {
  const parts = spans(laps)
  const gaps = parts.slice(1).map((part, i) => part.start - parts[i].end)
  return {
    count: laps.length,
    without_start_or_elapsed_time: laps.length - parts.length,
    overlapping_previous: count(gaps, (gap) => gap < -1),
    starting_when_previous_ends: count(gaps, (gap) => near(gap, 0)),
    starting_later: count(gaps, (gap) => gap > 1),
    message_time_agrees_with: describeWriting(laps, samples),
    samples: placeSamples(samples, parts),
    not_inside_one_session: count(parts, (lap) =>
      !sessions.some(({ start, end }) => lap.start >= start - 1 && lap.end <= end + 1)),
    ...describeFields(laps, LAP),
  }
}

// Pairs each stop of the timer with the next start.
function pauses(events) {
  const found = []
  let stopped = null
  for (const { values, time } of events) {
    if (values.event !== 0 || !has(time)) continue
    if (values.event_type === 0 && stopped !== null) {
      found.push({ start: stopped, end: time })
      stopped = null
    } else if ([1, 4, 8, 9].includes(values.event_type)) {
      stopped ??= time
    }
  }
  return found
}

function describePauses(samples, events) {
  const stops = pauses(events)
  const times = samples.map((sample) => sample.time).filter(has)
  const gaps = times.slice(1).map((end, i) => ({ start: times[i], end }))
    .filter(({ start, end }) => end - start > 1)
  return {
    count: stops.length,
    timer_events: count(events, ({ values }) => values.event === 0),
    gaps_over_1_second: gaps.length,
    gaps_during_a_pause: count(gaps, (gap) =>
      stops.some((stop) => stop.start < gap.end && stop.end > gap.start)),
  }
}

// Whether laps and sessions come before the samples. Null when there is nothing to compare.
function summariesFirst(messages) {
  const at = (...kinds) => messages.findIndex(({ number }) => kinds.includes(number))
  const [summary, sample] = [at(LAP, SESSION), at(RECORD)]
  return summary < 0 || sample < 0 ? null : summary < sample
}

function countKinds(messages) {
  const known = {}
  const unknown = {}
  for (const { number } of messages) {
    const name = PROFILE.messages[number]
    if (name) known[name] = (known[name] ?? 0) + 1
    else unknown[number] = (unknown[number] ?? 0) + 1
  }
  const others = Object.values(unknown)
  return {
    messages: known,
    unknown_message_types: others.length,
    unknown_messages: others.reduce((a, b) => a + b, 0),
  }
}

export function describeFit(bytes) {
  const { protocol, profile, messages } = decodeFit(bytes)
  const only = (number) => messages.filter((message) => message.number === number)
  const [samples, laps, sessions] = [only(RECORD), only(LAP), only(SESSION)]
  return {
    // The version is packed into one number, and the profile's differently from the other's.
    protocol_version: `${protocol >> 4}.${protocol & 15}`,
    profile_version: `${Math.floor(profile / 1000)}.${profile % 1000}`,
    is_activity: only(FILE_ID).some(({ values }) => values.type === 4),
    ...countKinds(messages),
    summaries_first: summariesFirst(messages),
    samples: { count: samples.length, times: describeTimes(samples), ...describeFields(samples, RECORD) },
    laps: describeLaps(laps, samples, spans(sessions)),
    sessions: {
      count: sessions.length,
      different_sports: new Set(sessions.map(({ values }) => values.sport)).size,
      without_start_or_elapsed_time: sessions.length - spans(sessions).length,
      message_time_agrees_with: describeWriting(sessions, samples),
      samples: placeSamples(samples, spans(sessions)),
    },
    pauses: describePauses(samples, only(EVENT)),
    developer_fields: {
      described: only(206).length,
      messages_with_values: count(messages, ({ developer }) => developer.length > 0),
    },
    excluded_data_present: {
      location: holds(messages, LOCATION),
      device: holds(messages, DEVICE),
      person: holds(messages, PERSON),
      workout_plan: holds(messages, WORKOUT),
      text: holdsText(messages),
    },
  }
}

// ---- The whole file -----------------------------------------------------------------

// A failure in one recording is reported in its place, so the others still count.
function describeRecordings(bytes) {
  try {
    return splitFit(bytes).map(describeFit)
  } catch (error) {
    if (!(error instanceof Refused)) throw error
    return [{ error: error.code }]
  }
}

// Gives every file in the download to `use`, one at a time, with its format.
function eachFile(path, limits, report, use) {
  const fd = openSync(path, 'r')
  try {
    const { size } = fstatSync(fd)
    report.packed_bytes = size
    if (size > limits.packedBytes) throw new Refused('download_too_large')
    const start = Buffer.alloc(Math.min(size, 4096))
    readSync(fd, start, 0, start.length, 0)
    report.format = detectFormat(start)
    if (report.format === 'fit') {
      if (size > limits.entryBytes) throw new Refused('entry_too_large')
      use(readFileSync(fd), 'fit')
    }
    if (report.format !== 'zip') return

    const entries = listEntries(fd, size, limits)
    report.entries = entries.length
    report.unpacked_bytes = 0
    for (const entry of entries) {
      const bytes = readEntry(fd, entry)
      report.unpacked_bytes += bytes.length
      const format = detectFormat(bytes)
      if (format === 'zip' || format === 'gzip') throw new Refused('nested_archive')
      report.contents[format] = (report.contents[format] ?? 0) + 1
      use(bytes, format)
    }
  } finally {
    closeSync(fd)
  }
}

export function inspectFile(path, limits = LIMITS) {
  const report = {
    parser_version: PARSER, field_table_version: PROFILE.version, format: null,
    packed_bytes: null, unpacked_bytes: null, entries: null, contents: {}, recordings: [],
  }
  try {
    eachFile(path, limits, report, (bytes, format) => {
      if (format === 'fit') report.recordings.push(...describeRecordings(bytes))
    })
    return report
  } catch (error) {
    if (!(error instanceof Refused)) throw error
    return { ...report, recordings: [], error: error.code }
  }
}

// The approved fields of the one recording in the download, or the reason for refusing it.
export function extractFile(path, policy, limits = LIMITS) {
  const parts = []
  const seen = {}
  try {
    eachFile(path, limits, { contents: seen }, (bytes, format) => {
      if (format === 'fit') parts.push(...splitFit(bytes))
      if (parts.length > 1) throw new Refused('several_recordings')
    })
    if (parts.length === 0) throw new Refused('no_recording')
    return { parser_version: PARSER, recording: extractFit(parts[0], policy) }
  } catch (error) {
    if (!(error instanceof Refused)) throw error
    return { parser_version: PARSER, error: error.code }
  }
}
