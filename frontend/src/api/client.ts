import type { components } from './schema'

type Health = components['schemas']['Health']

/**
 * - connected: the API answered and its database is usable
 * - database-unavailable: the API answered but reported a database problem
 * - unreachable: no valid answer from the API
 */
export type BackendState = 'connected' | 'database-unavailable' | 'unreachable'

const TIMEOUT_MS = 8000

function isHealth(value: unknown): value is Health {
  if (typeof value !== 'object' || value === null) return false
  const { status, database } = value as Record<string, unknown>
  return [status, database].every((field) => field === 'ok' || field === 'unavailable')
}

export async function fetchBackendState(): Promise<BackendState> {
  try {
    const response = await fetch('/api/v1/health', {
      headers: { Accept: 'application/json' },
      signal: AbortSignal.timeout(TIMEOUT_MS),
    })
    const body: unknown = await response.json()
    if (!isHealth(body)) return 'unreachable'
    return response.ok && body.status === 'ok' && body.database === 'ok'
      ? 'connected'
      : 'database-unavailable'
  } catch {
    // Network failure, timeout, or a body that is not JSON (for example the
    // development proxy's own error page when the backend is down).
    return 'unreachable'
  }
}
