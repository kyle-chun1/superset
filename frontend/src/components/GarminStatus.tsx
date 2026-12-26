import { useEffect, useState } from 'react'

import { fetchGarminState, type GarminState } from '../api/client'

const descriptions: Record<GarminState, { label: string; detail: string }> = {
  disabled: { label: 'Turned off', detail: 'This is the default.' },
  not_configured: { label: 'Not configured', detail: 'No API key file was found.' },
  configuration_invalid: {
    label: 'Configuration invalid',
    detail: 'A setting is wrong or the key file is unsafe. Check the server log and .env.example.',
  },
  live_unverified: {
    label: 'Set up, but never verified',
    detail: 'A key file exists. It has not been checked with Garmin.',
  },
}

export function GarminStatus() {
  const [state, setState] = useState<GarminState | 'checking' | null>('checking')

  useEffect(() => {
    let current = true
    void fetchGarminState().then((result) => {
      if (current) setState(result)
    })
    return () => {
      current = false
    }
  }, [])

  const shown =
    state === 'checking'
      ? { label: 'Checking…', detail: '' }
      : state === null
        ? { label: 'Unknown', detail: 'The backend did not answer.' }
        : descriptions[state]

  return (
    <section className="panel" aria-labelledby="garmin-heading">
      <h2 id="garmin-heading">Garmin integration</h2>
      <dl className="rows">
        <div>
          <dt>Setup</dt>
          <dd>
            {shown.label} <span className="muted">{shown.detail}</span>
          </dd>
        </div>
        <div>
          <dt>Live access</dt>
          <dd>
            Not verified <span className="muted">Verification with a real account is M1.3</span>
          </dd>
        </div>
      </dl>
      <p>
        The code for reading activities and health data has only been tested with synthetic
        responses. No Garmin data is imported or stored.
      </p>
    </section>
  )
}
