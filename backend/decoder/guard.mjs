// Loaded before anything else in the decoding process. Node's permission flags already
// deny other files, writing, child processes, workers and add-ons. They do not cover the
// network in Node 24, so this removes every way to reach it.
import { registerHooks } from 'node:module'
import process from 'node:process'

const ALLOWED = new Set(['node:buffer', 'node:fs', 'node:process', 'node:zlib'])

registerHooks({
  resolve(specifier, context, next) {
    const found = next(specifier, context)
    if (!found.url.startsWith('file:') && !ALLOWED.has(found.url)) {
      throw new Error('This module is not available here')
    }
    return found
  },
})

for (const name of ['fetch', 'WebSocket', 'EventSource', 'XMLHttpRequest']) {
  delete globalThis[name]
}
delete process.getBuiltinModule
