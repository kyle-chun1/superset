// Answers downloads in ways a normal web server would not. Prints its port when ready.
import net from 'node:net'
import process from 'node:process'
import { appendFileSync, readFileSync } from 'node:fs'

const [hits, archive] = process.argv.slice(2)
const file = readFileSync(archive)
const head = (status, headers) =>
  `HTTP/1.1 ${status} X\r\n${Object.entries({ Connection: 'close', ...headers })
    .map(([name, value]) => `${name}: ${value}\r\n`).join('')}\r\n`
const zip = { 'Content-Type': 'application/x-zip-compressed' }
const sized = (length) => ({ ...zip, 'Content-Length': length })

const answers = {
  '/valid': (s) => s.write(head(200, sized(file.length))) && s.end(file),
  '/no-length': (s) => s.write(head(200, zip)) && s.end(file),
  '/empty': (s) => s.end(head(200, sized(0))),
  '/announced-too-large': (s) => s.write(head(200, sized(1e9))),
  '/no-end': (s) => {
    s.write(head(200, zip))
    const timer = setInterval(() => s.write(Buffer.alloc(65536)), 2)
    s.on('close', () => clearInterval(timer))
  },
  '/bad-length': (s) => s.write(head(200, sized('12x'))) && s.end(file),
  '/cut-short': (s) => s.write(head(200, sized(file.length))) && s.end(file.subarray(0, 50)),
  '/reset': (s) => s.write(head(200, sized(file.length)), () =>
    s.write(file.subarray(0, 50), () => s.resetAndDestroy())),
  '/stall': (s) => s.write(head(200, sized(file.length))) && s.write(file.subarray(0, 50)),
  '/packed': (s) => s.write(head(200, { ...zip, 'Content-Encoding': 'gzip' })) && s.end(file),
  '/html': (s) => s.end(`${head(200, { 'Content-Type': 'text/html' })}PRIVATE-MARKER`),
  '/redirect': (s) => s.end(head(302, { Location: '/valid' })),
  '/unauthorized': (s) => s.end(`${head(401, {})}PRIVATE-MARKER`),
  '/forbidden': (s) => s.end(`${head(403, {})}PRIVATE-MARKER`),
  '/limited': (s) => s.end(head(429, { 'Retry-After': '30' })),
  '/no-content': (s) => s.end(head(204, {})),
}

const server = net.createServer((socket) => {
  socket.on('error', () => {})
  socket.once('data', (data) => {
    const text = data.toString('latin1')
    const path = text.split(' ')[1]
    appendFileSync(hits, `${JSON.stringify(text)}\n`)
    answers[path](socket)
  })
})
server.listen(0, '127.0.0.1', () => process.stdout.write(`${server.address().port}\n`))
