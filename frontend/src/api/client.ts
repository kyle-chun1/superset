import type { components } from './schema'

type Health = components['schemas']['Health']
export type GarminState = components['schemas']['GarminStatus']['status']
export type SyncStatus = components['schemas']['SyncStatus']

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

const GARMIN_STATES: readonly GarminState[] = [
  'disabled',
  'not_configured',
  'configuration_invalid',
  'live_unverified',
]

/** The local setup state, or null when the API gives no valid answer. */
export async function fetchGarminState(): Promise<GarminState | null> {
  try {
    const response = await fetch('/api/v1/integrations/garmin/status', {
      headers: { Accept: 'application/json' },
      signal: AbortSignal.timeout(TIMEOUT_MS),
    })
    const body = (await response.json()) as { status?: unknown } | null
    return GARMIN_STATES.find((state) => response.ok && state === body?.status) ?? null
  } catch {
    return null
  }
}

/** What synchronization has done, or null when the API gives no valid answer. */
export async function fetchSyncStatus(): Promise<SyncStatus | null> {
  try {
    const response = await fetch('/api/v1/sync/status', {
      headers: { Accept: 'application/json' },
      signal: AbortSignal.timeout(TIMEOUT_MS),
    })
    const body = (await response.json()) as SyncStatus | null
    // The backend checks the whole answer against the contract in its tests.
    return response.ok && Array.isArray(body?.domains) && Array.isArray(body.budgets) ? body : null
  } catch {
    return null
  }
}
