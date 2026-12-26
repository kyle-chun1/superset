import type { BackendConnection } from '../hooks/useBackendState'

const descriptions: Record<BackendConnection['state'], { label: string; tone: string }> = {
  checking: { label: 'Checking backend…', tone: 'neutral' },
  connected: { label: 'Backend connected', tone: 'good' },
  'database-unavailable': { label: 'Database unavailable', tone: 'bad' },
  unreachable: { label: 'Backend unreachable', tone: 'bad' },
}

export function BackendStatus({ state }: { state: BackendConnection['state'] }) {
  const { label, tone } = descriptions[state]
  return (
    <p className="status" data-tone={tone} role="status">
      {label}
    </p>
  )
}
