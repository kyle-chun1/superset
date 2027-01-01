import { useEffect, useState } from 'react'

import { fetchSyncStatus, noAnswer, type NoAnswer, type SyncStatus as Status } from '../api/client'

const states: Record<Status['state'], string> = {
  never_run: 'Never run',
  running: 'Running now',
  finished: 'Finished',
  suspended: 'Paused at a limit',
  failed: 'Failed',
  cancelled: 'Stopped by you',
  interrupted: 'Interrupted',
}
const backfill: Record<Status['backfill']['state'], string> = {
  not_configured: 'Not configured',
  not_started: 'Not started',
  in_progress: 'In progress',
  incomplete: 'Incomplete',
  complete: 'Complete',
}
const kinds: Record<Status['domains'][number]['operation'], string> = {
  activity_list: 'Activities',
  daily_summary: 'Daily health',
  sleep_daily: 'Sleep',
  hrv_daily: 'HRV',
  weight: 'Body',
}

const time = (value: string) =>
  new Date(value).toLocaleString(undefined, {
    dateStyle: 'medium',
    timeStyle: 'short',
  })
const words = (code: string) => code.replaceAll('_', ' ')
const count = (n: number, one: string, many = `${one}s`) =>
  `${n.toLocaleString()} ${n === 1 ? one : many}`

const excludable: Record<Status['excluded_domains'][number], string> = {
  activities: 'Activities',
  recordings: 'Recordings',
  daily: 'Daily health',
  sleep: 'Sleep',
  hrv: 'HRV',
  body: 'Body',
}
const availability: Record<Status['domains'][number]['availability'], string> = {
  available: 'In use',
  temporarily_unavailable: 'Not available for now',
  refused: 'Refused by Garmin',
  excluded: 'Excluded by you',
}

/** What is not in order, in the words of the owner. */
function attention(status: Status): string[] {
  const { activities, recordings, work } = status
  const found: [number, string][] = [
    [work.failed, `${count(work.failed, 'task')} failed and will not be repeated soon unless you ask`],
    [work.review, `${count(work.review, 'task')} need${work.review === 1 ? 's' : ''} a decision`],
    [
      recordings.conflict,
      `${count(recordings.conflict, 'recording')} quarantined, because the file contradicts its activity`,
    ],
    [
      recordings.review_required + recordings.unsupported,
      `${count(recordings.review_required + recordings.unsupported, 'recording')} withheld`,
    ],
    [
      recordings.outdated,
      `${count(recordings.outdated, 'activity', 'activities')} with an outdated recording`,
    ],
    [
      status.outdated_interpretations,
      `${count(status.outdated_interpretations, 'value set')} out of date, because new data could not be used`,
    ],
    [
      status.outdated_time_zones,
      `${count(status.outdated_time_zones, 'activity', 'activities')} with local times from other time zone tables`,
    ],
    [
      status.absent_records,
      `${count(status.absent_records, 'record')} not found at Garmin in the last checks. Nothing was deleted here`,
    ],
  ]
  const refused = [
    ...status.domains.filter((domain) => domain.refused).map((domain) => kinds[domain.operation]),
    ...(activities.details_refused ? ['Details of activities'] : []),
    ...(activities.files_refused ? ['Original files'] : []),
  ]
  return [
    ...(status.settings_valid ? [] : ['The settings file is not valid. Check the server log']),
    ...(status.credential_refused ? ['Garmin refused the API key'] : []),
    ...(status.recovery_unverified
      ? ['Stopped after a restoration, because earlier requests are unknown']
      : []),
    ...refused.map((kind) => `${kind}: Garmin refuses the requests. Nothing is read`),
    ...found.filter(([n]) => n > 0).map(([, text]) => text),
  ]
}

function Details({ status }: { status: Status }) {
  const { last_run: run, activities, work } = status
  const problems = attention(status)
  const overdue =
    status.domains.reduce((sum, domain) => sum + domain.days_overdue, 0) +
    activities.details_overdue +
    activities.files_overdue
  return (
    <>
      <dl className="rows">
        <div>
          <dt>Latest run</dt>
          <dd>
            {states[status.state]}{' '}
            <span className="muted">
              {[
                status.reason && words(status.reason),
                run && `${words(run.mode)}, ${time(run.finished_at ?? run.started_at)}`,
                run && count(run.requests, 'request'),
              ]
                .filter(Boolean)
                .join(' · ')}
            </span>
          </dd>
        </div>
        <div>
          <dt>Last success</dt>
          <dd>{status.last_success_at ? time(status.last_success_at) : 'Never'}</dd>
        </div>
        <div>
          <dt>History</dt>
          <dd>
            {backfill[status.backfill.state]}{' '}
            <span className="muted">
              {status.backfill.history_start
                ? `${status.backfill.days_done.toLocaleString()} of ${status.backfill.days_total.toLocaleString()} days since ${status.backfill.history_start}`
                : 'The earliest day is not set'}
            </span>
          </dd>
        </div>
        <div>
          <dt>Activities</dt>
          <dd>
            {activities.stored.toLocaleString()}{' '}
            <span className="muted">
              {activities.with_detail.toLocaleString()} with details,{' '}
              {activities.with_file.toLocaleString()} with a recording
            </span>
          </dd>
        </div>
        <div>
          <dt>Waiting</dt>
          <dd>
            {count(work.ready + work.waiting + work.running, 'task')}{' '}
            <span className="muted">
              {overdue > 0 && `${overdue.toLocaleString()} checks overdue`}
            </span>
          </dd>
        </div>
        <div>
          <dt>Requests left</dt>
          <dd>
            {status.budgets.map((budget) => (
              <span key={budget.category} className="muted budget">
                {budget.category}: {budget.hour_left} this hour, {budget.day_left} today
              </span>
            ))}
          </dd>
        </div>
        {status.excluded_domains.length > 0 && (
          <div>
            <dt>Excluded</dt>
            <dd>
              {status.excluded_domains.map((domain) => excludable[domain]).join(', ')}{' '}
              <span className="muted">A success says nothing about these</span>
            </dd>
          </div>
        )}
        {status.cooldown_until && (
          <div>
            <dt>Pause</dt>
            <dd>
              Until {time(status.cooldown_until)}{' '}
              <span className="muted">
                {status.cooldown_reason && words(status.cooldown_reason)}
              </span>
            </dd>
          </div>
        )}
      </dl>
      {problems.length > 0 && (
        <>
          <h3>Needs attention</h3>
          <ul>
            {problems.map((problem) => (
              <li key={problem}>{problem}.</li>
            ))}
          </ul>
        </>
      )}
      <div className="table-scroll">
        <table>
          <caption>Days read from Garmin. Days that are not counted were never asked for.</caption>
          <thead>
            <tr>
              <th scope="col">Data</th>
              <th scope="col">Newest day read</th>
              <th scope="col">Complete</th>
              <th scope="col">Of these empty</th>
              <th scope="col">Partial</th>
              <th scope="col">Failed</th>
              <th scope="col">State</th>
            </tr>
          </thead>
          <tbody>
            {status.domains.map((domain) => (
              <tr key={domain.operation}>
                <th scope="row">{kinds[domain.operation]}</th>
                <td>{domain.newest_day_read ?? 'Never'}</td>
                <td>{domain.days_complete.toLocaleString()}</td>
                <td>{domain.days_empty.toLocaleString()}</td>
                <td>{domain.days_partial.toLocaleString()}</td>
                <td>{domain.days_failed.toLocaleString()}</td>
                <td>{availability[domain.availability]}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    </>
  )
}

export function SyncStatus() {
  const [status, setStatus] = useState<Status | 'checking' | NoAnswer>('checking')

  useEffect(() => {
    let current = true
    void fetchSyncStatus().then((result) => {
      if (current) setStatus(result)
    })
    return () => {
      current = false
    }
  }, [])

  return (
    <section className="panel" aria-labelledby="sync-heading">
      <h2 id="sync-heading">Synchronization</h2>
      {status === 'checking' && <p>Checking…</p>}
      {(status === null || status === 'signed-out') && <p>Unknown. {noAnswer(status)}</p>}
      {typeof status === 'object' && status !== null && <Details status={status} />}
      <p>
        Synchronization has only been tested with synthetic data. Reading from Garmin is not enabled
        in this version.
      </p>
    </section>
  )
}
