// The decoding process: node <restrictions> main.mjs FILE. Prints one JSON object. It
// says nothing else, because an unexpected error could quote the file.
import process from 'node:process'
import { inspectFile } from './inspect.mjs'

try {
  const report = inspectFile(process.argv[2])
  report.peak_memory_mib = Math.ceil(process.resourceUsage().maxRSS / 1024)
  process.stdout.write(JSON.stringify(report))
} catch {
  process.exitCode = 1
}
