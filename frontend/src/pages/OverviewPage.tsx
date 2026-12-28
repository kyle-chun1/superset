import { useBackendConnection } from '../components/AppShell'
import { ExternalServices } from '../components/ExternalServices'
import { PageHeader } from '../components/PageHeader'
import { SyntheticWeightDemo } from '../features/demo/SyntheticWeightDemo'

const explanations = {
  checking: 'Waiting for the local API to answer.',
  connected: 'The local API is running and its database is ready.',
  'database-unavailable':
    'The local API is running, but it cannot use its database. Check the backend log for the reason.',
  unreachable: 'The local API did not answer. Start it with “make dev”, then check again.',
}

export function OverviewPage() {
  const { state, recheck } = useBackendConnection()
  const checking = state === 'checking'
  return (
    <>
      <PageHeader
        title="Overview"
        summary="No fitness data is recorded yet. This page will summarize every module as they are built."
      />
      <SyntheticWeightDemo />
      <div className="columns">
        <section className="panel" aria-labelledby="backend-heading">
          <h2 id="backend-heading">Local backend</h2>
          <p>{explanations[state]}</p>
          {/* Not "disabled", which would take the keyboard focus away. */}
          <button type="button" onClick={checking ? undefined : recheck} aria-disabled={checking}>
            Check again
          </button>
        </section>
        <ExternalServices />
      </div>
    </>
  )
}
