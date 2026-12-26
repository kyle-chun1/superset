import { PageHeader } from '../components/PageHeader'
import type { PlannedModule } from '../navigation'

export function PlannedModulePage({ module }: { module: PlannedModule }) {
  return (
    <>
      <PageHeader title={module.title} summary={module.summary} />
      <section className="panel" aria-labelledby="planned-heading">
        <div className="panel-heading">
          <h2 id="planned-heading">Not built yet</h2>
          <span className="tag">Planned for {module.milestone}</span>
        </div>
        <p>This page will include:</p>
        <ul className="capabilities">
          {module.capabilities.map((capability) => (
            <li key={capability}>{capability}</li>
          ))}
        </ul>
      </section>
    </>
  )
}
