import assert from 'node:assert/strict'
import { Buffer } from 'node:buffer'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { after, test } from 'node:test'
import { deflateRawSync } from 'node:zlib'
import { LIMITS, detectFormat, inspectFile } from '../inspect.mjs'
import { MARKER, ordinaryRun, privateRun, zipFile } from './fixtures.mjs'

const dir = mkdtempSync(join(tmpdir(), 'superset-test-'))
after(() => rmSync(dir, { recursive: true }))

function inspect(bytes, limits) {
  const path = join(dir, 'download')
  writeFileSync(path, bytes)
  return inspectFile(path, { ...LIMITS, ...limits })
}
const run = ordinaryRun()
const fit = { name: 'a.fit', bytes: run }
const refused = (bytes, code, limits) => {
  const report = inspect(bytes, limits)
  assert.equal(report.error, code)
  assert.deepEqual(report.recordings, [])
}

test('an archive with one recording, compressed or stored', () => {
  for (const method of [8, 0]) {
    const report = inspect(zipFile([{ ...fit, method }]))
    assert.equal(report.error, undefined)
    assert.equal(report.format, 'zip')
    assert.equal(report.entries, 1)
    assert.equal(report.unpacked_bytes, run.length)
    assert.deepEqual(report.contents, { fit: 1 })
    assert.equal(report.recordings[0].samples.count, 6)
  }
})

test('several entries, folders and other formats are described', () => {
  const report = inspect(zipFile([
    { name: 'folder/', method: 0, mode: 0x41ed },
    { ...fit, name: 'folder/a.fit', mode: 0x81a4 },
    { name: 'b.gpx', bytes: Buffer.from('<?xml version="1.0"?><gpx version="1.1">') },
    { name: 'c.fit', bytes: Buffer.from([1, 2, 3, 4]) },
    { name: 'd', bytes: Buffer.alloc(0) },
  ]))
  assert.equal(report.entries, 4)
  assert.deepEqual(report.contents, { fit: 1, gpx: 1, unsupported: 1, empty: 1 })
  assert.equal(report.recordings.length, 1)
})

test('one damaged recording does not hide the others', () => {
  const report = inspect(zipFile([fit, { name: 'b.fit', bytes: run.subarray(0, 150) }]))
  assert.equal(report.recordings[0].samples.count, 6)
  assert.deepEqual(report.recordings[1], { error: 'fit_truncated' })
})

test('empty archives and files that are not archives', () => {
  assert.equal(inspect(zipFile([])).entries, 0)
  assert.equal(inspect(run).format, 'fit')
  assert.equal(inspect(run).recordings[0].samples.count, 6)
  assert.equal(inspect(Buffer.from('{"error":"x"}')).format, 'json')
  assert.equal(inspect(Buffer.alloc(0)).format, 'empty')
  assert.equal(detectFormat(Buffer.from('\u{feff}<TrainingCenterDatabase xmlns="x">')), 'tcx')
  assert.equal(detectFormat(Buffer.from('<html>')), 'other_xml')
})

test('sizes and counts are limited', () => {
  const archive = zipFile([fit, { ...fit, name: 'b.fit' }])
  refused(archive, 'download_too_large', { packedBytes: archive.length - 1 })
  refused(archive, 'too_many_entries', { entries: 1 })
  refused(archive, 'entry_too_large', { entryBytes: run.length - 1 })
  refused(archive, 'unpacked_too_large', { totalBytes: 2 * run.length - 1 })
  refused(run, 'entry_too_large', { entryBytes: run.length - 1 })
  assert.equal(inspect(archive, {
    packedBytes: archive.length, entries: 2, entryBytes: run.length, totalBytes: 2 * run.length,
  }).error, undefined)
})

test('content that unpacks to more or less than declared is refused', () => {
  // One megabyte of zeros packs to about a kilobyte.
  const bytes = Buffer.alloc(1024 * 1024)
  refused(zipFile([{ name: 'a', bytes }]), 'entry_too_large', { entryBytes: 1000 })
  refused(zipFile([{ name: 'a', bytes, size: 1000 }]), 'size_mismatch', { entryBytes: 1000 })
  refused(zipFile([{ ...fit, size: run.length + 1 }]), 'size_mismatch')
  refused(zipFile([{ ...fit, size: 0 }]), 'size_mismatch')
})

test('unsafe names are refused', () => {
  for (const name of [
    '/a.fit', '../a.fit', 'a/../../b.fit', '..', 'C:\\a.fit', 'c:a.fit', 'a\\b.fit', 'a\0.fit', '',
  ]) {
    refused(zipFile([{ ...fit, name }]), 'unsafe_path')
  }
})

test('links and special files are refused', () => {
  const file = { name: 'a', bytes: Buffer.from('/etc/passwd') }
  for (const mode of [0xa1ff, 0x1180, 0x2180, 0x6180, 0xc180]) {
    refused(zipFile([{ ...file, mode }]), 'link_or_special_file')
  }
  const extra = Buffer.concat([Buffer.from([0x0d, 0, 15, 0]), Buffer.alloc(12), Buffer.from('abc')])
  refused(zipFile([{ ...file, extra }]), 'link_or_special_file')
})

test('duplicate, encrypted, nested and unusual entries are refused', () => {
  refused(zipFile([fit, { ...fit, name: 'A.FIT' }]), 'duplicate_entry')
  refused(zipFile([{ ...fit, flags: 1 }]), 'archive_encrypted')
  refused(zipFile([{ name: 'a.zip', bytes: zipFile([fit]) }]), 'nested_archive')
  refused(zipFile([{ name: 'a', bytes: Buffer.from([0x1f, 0x8b, 8, 0]) }]), 'nested_archive')
  refused(zipFile([{ ...fit, method: 12 }]), 'archive_unsupported')
})

test('damaged and inconsistent archives are refused', () => {
  const good = zipFile([fit])
  const packed = deflateRawSync(run)
  for (const bytes of [
    good.subarray(0, good.length - 1), good.subarray(0, 100), Buffer.concat([good, Buffer.from('x')]),
    zipFile([fit], { count: 2 }), zipFile([fit, { ...fit, name: 'b' }], { count: 1 }),
    zipFile([{ ...fit, crc: 1 }]), zipFile([{ ...fit, localName: 'b.fit' }]),
    zipFile([{ ...fit, offset: 5 }]), zipFile([fit, { ...fit, name: 'b.fit', offset: 0 }]),
    zipFile([{ ...fit, packed: Buffer.from('not deflate') }]),
    zipFile([{ ...fit, packed: packed.subarray(0, packed.length - 5) }]),
    zipFile([{ ...fit, packed: Buffer.concat([packed, Buffer.from('hidden')]) }]),
  ]) {
    refused(bytes, 'archive_malformed')
  }
})

test('nothing private is reported', () => {
  const report = inspect(zipFile([{ name: `${MARKER}.fit`, bytes: privateRun() }]))
  const text = JSON.stringify(report)
  for (const secret of [
    MARKER, 'position', '512345', '112345', '147', '148', '43210', '43211', '987654321',
    '77123456', '305419896', '1262736', '65000', '41,',
  ]) {
    assert.equal(text.includes(secret), false, secret)
  }
  assert.deepEqual(report.recordings[0].excluded_data_present, {
    location: true, device: true, person: true, workout_plan: true, text: true,
  })
  assert.equal(report.recordings[0].developer_fields.described, 1)
  assert.equal(inspect(zipFile([fit])).recordings[0].excluded_data_present.location, false)
})
