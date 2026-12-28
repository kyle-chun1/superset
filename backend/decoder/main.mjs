// The decoding process: node <restrictions> main.mjs FILE [POLICY]. Prints one JSON object:
// a description without any measurement or, with a storage policy, the fields it allows. It
// says nothing else, because an unexpected error could quote the file.
import { readFileSync } from 'node:fs'
import process from 'node:process'
import { extractFile, inspectFile } from './inspect.mjs'

try {
  const [file, policy] = process.argv.slice(2)
  const report = policy
    ? extractFile(file, JSON.parse(readFileSync(policy, 'utf8')))
    : inspectFile(file)
  report.peak_memory_mib = Math.ceil(process.resourceUsage().maxRSS / 1024)
  process.stdout.write(JSON.stringify(report))
} catch {
  process.exitCode = 1
}
