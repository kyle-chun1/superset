const services = [
  { name: 'Garmin', plan: 'Reading from Garmin is not enabled before M2.6' },
  { name: 'Google Calendar', plan: 'Integration planned for M6' },
]

export function ExternalServices() {
  return (
    <section className="panel" aria-labelledby="services-heading">
      <h2 id="services-heading">External services</h2>
      <dl className="rows">
        {services.map(({ name, plan }) => (
          <div key={name}>
            <dt>{name}</dt>
            <dd>
              Not connected <span className="muted">{plan}</span>
            </dd>
          </div>
        ))}
      </dl>
    </section>
  )
}
