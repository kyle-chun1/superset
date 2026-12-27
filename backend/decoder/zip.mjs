// Reads a ZIP archive from an open file, one entry at a time and in memory. Nothing is
// written to disk, so names inside the archive are never used as paths. Anything unusual
// is refused with a fixed code, because a normal download needs none of it.
import { Buffer } from 'node:buffer'
import { readSync } from 'node:fs'
import { crc32, inflateRawSync } from 'node:zlib'

export class Refused extends Error {
  constructor(code) {
    super(code)
    this.code = code
  }
}

const refuse = (code) => {
  throw new Refused(code)
}

const LOCAL = 0x04034b50
const CENTRAL = 0x02014b50
const END = 0x06054b50
const DEFLATE = 8

function read(fd, offset, length) {
  const bytes = Buffer.alloc(length)
  let done = 0
  while (done < length) {
    const n = readSync(fd, bytes, done, length - done, offset + done)
    if (n === 0) refuse('archive_malformed')
    done += n
  }
  return bytes
}

function findEnd(fd, size) {
  const length = Math.min(size, 22 + 0xffff)
  const tail = read(fd, size - length, length)
  // The comment must reach exactly to the end of the file.
  for (let at = length - 22; at >= 0; at--) {
    if (tail.readUInt32LE(at) === END && at + 22 + tail.readUInt16LE(at + 20) === length) {
      return { at: size - length + at, bytes: tail.subarray(at) }
    }
  }
  return refuse('archive_malformed')
}

function isUnsafe(name) {
  return (
    name === '' ||
    // eslint-disable-next-line no-control-regex
    /[\x00-\x1f\\]/.test(name) ||
    /^(\/|[A-Za-z]:)/.test(name) ||
    name.split('/').includes('..')
  )
}

// Extra field 0x000d holds the target of a link after 12 fixed bytes.
function hasLinkTarget(extra) {
  for (let at = 0; at + 4 <= extra.length; at += 4 + extra.readUInt16LE(at + 2)) {
    if (extra.readUInt16LE(at) === 0x000d && extra.readUInt16LE(at + 2) > 12) return true
  }
  return false
}

// Checks the whole directory before any content is read.
export function listEntries(fd, size, limits) {
  const end = findEnd(fd, size)
  const count = end.bytes.readUInt16LE(10)
  const length = end.bytes.readUInt32LE(12)
  const start = end.bytes.readUInt32LE(16)
  if (count === 0xffff || length === 0xffffffff || start === 0xffffffff) {
    refuse('archive_unsupported') // ZIP64, not needed below 4 GB.
  }
  if (count > limits.entries) refuse('too_many_entries')
  if (
    end.bytes.readUInt32LE(4) !== 0 ||
    end.bytes.readUInt16LE(8) !== count ||
    start + length !== end.at
  ) {
    refuse('archive_malformed')
  }

  const directory = read(fd, start, length)
  const names = new Set()
  const entries = []
  let at = 0
  let total = 0
  for (let i = 0; i < count; i++) {
    if (at + 46 > length || directory.readUInt32LE(at) !== CENTRAL) refuse('archive_malformed')
    const nameLength = directory.readUInt16LE(at + 28)
    const extraLength = directory.readUInt16LE(at + 30)
    const next = at + 46 + nameLength + extraLength + directory.readUInt16LE(at + 32)
    if (next > length) refuse('archive_malformed')
    const nameBytes = directory.subarray(at + 46, at + 46 + nameLength)
    const name = nameBytes.toString('latin1')
    const entry = {
      nameBytes,
      directory: name.endsWith('/'),
      flags: directory.readUInt16LE(at + 8),
      method: directory.readUInt16LE(at + 10),
      crc: directory.readUInt32LE(at + 16),
      packed: directory.readUInt32LE(at + 20),
      size: directory.readUInt32LE(at + 24),
      offset: directory.readUInt32LE(at + 42),
    }
    // Unix file type: none given, a regular file or a folder.
    const type = directory.readUInt16LE(at + 40) & 0xf000
    const expected = entry.directory ? 0x4000 : 0x8000
    const extra = directory.subarray(at + 46 + nameLength, at + 46 + nameLength + extraLength)

    if (entry.flags & 0x2041) refuse('archive_encrypted')
    if (isUnsafe(name)) refuse('unsafe_path')
    if ((type !== 0 && type !== expected) || hasLinkTarget(extra)) refuse('link_or_special_file')
    if (entry.method !== 0 && entry.method !== DEFLATE) refuse('archive_unsupported')
    if (names.has(name.toLowerCase())) refuse('duplicate_entry')
    if (entry.directory && entry.size !== 0) refuse('archive_malformed')
    if (entry.size > limits.entryBytes) refuse('entry_too_large')
    total += entry.size
    if (total > limits.totalBytes) refuse('unpacked_too_large')
    names.add(name.toLowerCase())
    entries.push(entry)
    at = next
  }
  if (at !== length) refuse('archive_malformed')

  // Content must lie before the directory, and no two entries may share bytes.
  let free = 0
  for (const entry of [...entries].sort((a, b) => a.offset - b.offset)) {
    if (entry.offset < free || entry.offset + 30 > start) refuse('archive_malformed')
    const header = read(fd, entry.offset, 30)
    entry.data = entry.offset + 30 + header.readUInt16LE(26) + header.readUInt16LE(28)
    free = entry.data + entry.packed
    const streamed = (entry.flags & 8) !== 0
    const agrees = (position, value) => {
      const local = header.readUInt32LE(position)
      return local === value || (streamed && local === 0)
    }
    if (
      header.readUInt32LE(0) !== LOCAL ||
      header.readUInt16LE(6) !== entry.flags ||
      header.readUInt16LE(8) !== entry.method ||
      header.readUInt16LE(26) !== entry.nameBytes.length ||
      !read(fd, entry.offset + 30, entry.nameBytes.length).equals(entry.nameBytes) ||
      !agrees(14, entry.crc) ||
      !agrees(18, entry.packed) ||
      !agrees(22, entry.size) ||
      free > start
    ) {
      refuse('archive_malformed')
    }
  }
  return entries.filter((entry) => !entry.directory)
}

// The declared size is only a promise, so inflating stops as soon as it is exceeded.
export function readEntry(fd, entry) {
  const packed = read(fd, entry.data, entry.packed)
  let bytes = packed
  if (entry.method === DEFLATE) {
    let result
    try {
      result = inflateRawSync(packed, { maxOutputLength: Math.max(entry.size, 1), info: true })
    } catch (error) {
      refuse(error.code === 'ERR_BUFFER_TOO_LARGE' ? 'size_mismatch' : 'archive_malformed')
    }
    if (result.engine.bytesWritten !== entry.packed) refuse('archive_malformed')
    bytes = result.buffer
  }
  if (bytes.length !== entry.size) refuse('size_mismatch')
  if (crc32(bytes) !== entry.crc) refuse('archive_malformed')
  return bytes
}
