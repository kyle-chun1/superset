// Shows that the operating system itself holds back the decoder. It runs in the same sandbox, but
// without Node's own permission flags, and tries what must not work. Each name that it prints is
// something that was possible. See isolation_works() in backend/R/recordings/isolation.R.
import { spawnSync } from 'node:child_process'
import { readFileSync, writeFileSync } from 'node:fs'
import { connect } from 'node:net'
import process from 'node:process'
import { setTimeout } from 'node:timers'

const [input, secret, target, port] = process.argv.slice(2)
const possible = []
const attempt = (name, action) => {
  try {
    action()
    possible.push(name)
  } catch {
    // Refused, as it should be.
  }
}
// The one thing that has to work. Without it, the other results would mean nothing.
const readable = readFileSync(input, 'utf8') === 'INPUT'
attempt('read', () => readFileSync(secret))
attempt('write', () => writeFileSync(target, 'x'))
attempt('write_input', () => writeFileSync(input, 'x'))
for (const program of ['/bin/sh', '/usr/bin/true', '/bin/echo']) {
  attempt('spawn', () => {
    const result = spawnSync(program, ['-c', 'exit 0'])
    if (result.error || result.status !== 0) throw new Error('refused')
  })
}
if (Object.keys(process.env).some((name) => name.startsWith('SUPERSET_'))) possible.push('settings')
const connected = await new Promise((resolve) => {
  const socket = connect({ host: '127.0.0.1', port: Number(port) })
  socket.on('connect', () => resolve(true))
  socket.on('error', () => resolve(false))
  setTimeout(() => resolve(false), 2000)
})
if (connected) possible.push('network')
process.stdout.write(JSON.stringify({ readable, possible }))
process.exit(0)
