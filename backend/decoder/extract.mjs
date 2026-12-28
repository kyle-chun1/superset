// Takes only the approved fields out of one recording. Everything else in the file ends
// here, in memory: this module never returns a name, a value or a number that the storage
// policy does not list. Numbers stay exactly as the device encoded them.
import {
  BASE_TYPES, EVENT, FILE_ID, LAP, PROFILE, RECORD, SESSION, TIMESTAMP, decodeFit, decodeValue,
} from './fit.mjs'
import { Refused } from './zip.mjs'

// 50,000 samples are 14 hours at one each second. The memory limit can come first: 40,000
// samples with 25 fields were read, 60,000 with 41 fields were not.
export const ROW_LIMITS = { samples: 50000, laps: 5000, timer_events: 20000 }

// Kinds of message that Superset does not read yet. That a file has them is worth knowing.
const UNREAD = { swimming_lengths: 101, heart_rate_variability: 78, strength_sets: 225 }

// Why a value is missing. They stay apart, because "no measurement" is not "not in the file".
const cell = (message, { number, type }) => {
  if (number === TIMESTAMP && message.compressed) return { value: message.time, rebuilt: true }
  const found = message.fields.filter((field) => field.field_definition_number === number)
  if (found.length === 0) return { problem: 'absent' }
  if (found.length > 1) return { problem: 'unreadable' }
  if (BASE_TYPES[found[0].base_type]?.name !== type) return { problem: 'wrong_type' }
  const value = decodeValue(found[0], message.little)
  if (value === null) return { problem: 'invalid' }
  return typeof value === 'number' ? { value } : { problem: 'unreadable' }
}

// Rows that share a property, as [first row, number of rows]. Rows count from 1.
function addToRuns(runs, row) {
  const last = runs.at(-1)
  if (last && last[0] + last[1] === row) last[1] += 1
  else runs.push([row, 1])
}

function takeField(messages, spec) {
  const values = []
  const runs = {}
  messages.forEach((message, i) => {
    const { value = null, problem, rebuilt } = cell(message, spec)
    values.push(value)
    if (problem) addToRuns(runs[problem] ??= [], i + 1)
    if (rebuilt) addToRuns(runs.rebuilt ??= [], i + 1)
  })
  // A field without any value needs no list of nothing.
  return values.every((value) => value === null) ? runs : { ...runs, values }
}

function takeBlock(messages, { fields }) {
  const taken = Object.entries(fields).map(([name, spec]) => [name, takeField(messages, spec)])
  return { rows: messages.length, fields: Object.fromEntries(taken) }
}

const allowed = (message, only, fields) => Object.entries(only ?? {}).every(([name, values]) =>
  values.includes(cell(message, fields[name]).value))

// How many different fields and kinds of message were left out. A number and no names.
function countUnlisted(messages, blocks) {
  const listed = new Set(Object.values(blocks).flatMap(({ message, fields }) =>
    Object.values(fields).map(({ number }) => `${message}.${number}`)))
  const seen = new Set()
  for (const { number, fields } of messages) {
    for (const { field_definition_number: field } of fields) seen.add(`${number}.${field}`)
  }
  return [...seen].filter((name) => !listed.has(name)).length
}

export function extractFit(bytes, policy, limits = ROW_LIMITS) {
  const { protocol, profile, messages } = decodeFit(bytes)
  const only = (number) => messages.filter((message) => message.number === number)
  if (!only(FILE_ID).some(({ values }) => values.type === 4)) throw new Refused('not_an_activity')
  const sessions = only(SESSION).length
  if (sessions > 1) throw new Refused('several_sessions')
  if (only(RECORD).length + only(LAP).length === 0) throw new Refused('empty_recording')

  const blocks = {}
  const unsupported = Object.keys(UNREAD).filter((name) => only(UNREAD[name]).length > 0)
  if (messages.some(({ developer }) => developer?.length > 0)) unsupported.push('developer_fields')
  for (const [kind, spec] of Object.entries(policy.blocks)) {
    const candidates = only(spec.message)
    const kept = candidates.filter((message) => allowed(message, spec.only, spec.fields))
    if (kept.length > limits[kind]) throw new Refused('too_many_rows')
    blocks[kind] = takeBlock(kept, spec)
    // A timer event of an unknown kind, or an event whose kind cannot be read. Events that
    // are clearly something else are of no interest.
    if (spec.message === EVENT && candidates.some((message) =>
      (cell(message, spec.fields.event).value ?? 0) === 0 && !kept.includes(message))) {
      unsupported.push('timer_events')
    }
  }
  return {
    protocol: `${protocol >> 4}.${protocol & 15}`,
    profile: `${Math.floor(profile / 1000)}.${profile % 1000}`,
    field_table: PROFILE.version,
    sessions, blocks,
    unsupported,
    unlisted_fields: countUnlisted(messages, policy.blocks),
  }
}
