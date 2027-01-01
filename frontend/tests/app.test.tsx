import { act, render, screen, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { MemoryRouter } from 'react-router'
import { beforeEach, describe, expect, it, vi } from 'vitest'

import type { SyncStatus } from '../src/api/client'
import { App } from '../src/App'
import { destinations, plannedModules } from '../src/navigation'

// jsdom has no layout engine, so the real chart is covered by the end-to-end tests.
vi.mock('../src/components/LineChart', () => ({ default: () => <div data-testid="chart" /> }))

const healthy = () => Response.json({ status: 'ok', database: 'ok' })
const unhealthy = () =>
  Response.json({ status: 'unavailable', database: 'unavailable' }, { status: 503 })

let systemIsDark = false
let notifySystemTheme = () => {}
const fetchMock = vi.fn<(url: string) => Promise<Response>>()

beforeEach(() => {
  systemIsDark = false
  fetchMock.mockReset().mockImplementation(() => Promise.resolve(healthy()))
  vi.stubGlobal('fetch', fetchMock)
  vi.stubGlobal('scrollTo', vi.fn())
  vi.stubGlobal('matchMedia', () => ({
    get matches() {
      return systemIsDark
    },
    addEventListener: (_: string, listener: () => void) => (notifySystemTheme = listener),
    removeEventListener: () => {},
  }))
})

async function renderApp(path = '/') {
  const view = render(
    <MemoryRouter initialEntries={[path]}>
      <App />
    </MemoryRouter>,
  )
  await screen.findByText(/^(Backend|Database) (connected|unavailable|unreachable)$/)
  return view
}

const appliedTheme = () => document.documentElement.dataset.theme

describe('navigation', () => {
  it('lists all nine approved destinations in order', async () => {
    await renderApp()
    const links = within(screen.getByRole('navigation', { name: 'Main' })).getAllByRole('link')
    expect(links.map((link) => link.textContent)).toEqual([
      'Overview',
      'Running',
      'Strength',
      'Recovery',
      'Body',
      'Nutrition',
      'Schedule',
      'Analytics',
      'Settings',
    ])
  })

  it('changes the page, title, current link and focus', async () => {
    await renderApp()
    for (const { title } of [...destinations].reverse()) {
      const link = screen.getByRole('link', { name: title })
      await userEvent.click(link)
      expect(screen.getByRole('heading', { level: 1 })).toHaveTextContent(title)
      expect(document.title).toBe(`${title} · superset`)
      expect(link).toHaveAttribute('aria-current', 'page')
    }
    expect(screen.getByRole('main')).toHaveFocus()
  })

  it('handles unknown addresses', async () => {
    await renderApp('/nope')
    expect(screen.getByRole('heading', { level: 1 })).toHaveTextContent('Page not found')
  })

  it('opens and closes the mobile menu', async () => {
    await renderApp()
    const button = screen.getByRole('button', { name: 'Menu' })
    await userEvent.click(button)
    expect(button).toHaveAttribute('aria-expanded', 'true')
    await userEvent.click(screen.getByRole('link', { name: 'Body' }))
    expect(button).toHaveAttribute('aria-expanded', 'false')
  })
})

describe('theme', () => {
  it('follows the system by default, including live changes', async () => {
    await renderApp()
    expect(screen.getByRole('radio', { name: 'System' })).toBeChecked()
    expect(appliedTheme()).toBe('light')
    systemIsDark = true
    act(() => notifySystemTheme())
    expect(appliedTheme()).toBe('dark')
  })

  it('applies a choice and keeps it after a reload', async () => {
    const { unmount } = await renderApp()
    await userEvent.click(screen.getByRole('radio', { name: 'Dark' }))
    expect(appliedTheme()).toBe('dark')
    unmount()
    await renderApp()
    expect(screen.getByRole('radio', { name: 'Dark' })).toBeChecked()
    expect(appliedTheme()).toBe('dark')
  })

  it('ignores an invalid stored value', async () => {
    localStorage.setItem('superset.theme', 'sepia')
    await renderApp()
    expect(screen.getByRole('radio', { name: 'System' })).toBeChecked()
  })
})

describe('backend status', () => {
  it('shows a check in progress before any answer', () => {
    fetchMock.mockReturnValue(new Promise(() => {}))
    render(
      <MemoryRouter>
        <App />
      </MemoryRouter>,
    )
    expect(screen.getByRole('status')).toHaveTextContent('Checking backend…')
  })

  it('shows a healthy backend', async () => {
    await renderApp()
    expect(screen.getByRole('status')).toHaveTextContent('Backend connected')
  })

  it.each([
    ['a refused connection', () => Promise.reject(new TypeError('Failed to fetch'))],
    ['a proxy error page', () => Promise.resolve(new Response('', { status: 500 }))],
    ['an unexpected body', () => Promise.resolve(Response.json({ status: 'ok' }))],
  ])('treats %s as unreachable', async (_, respond) => {
    fetchMock.mockImplementation(respond)
    await renderApp()
    expect(screen.getByRole('status')).toHaveTextContent('Backend unreachable')
  })

  it('separates a database problem from an unreachable API, and recovers', async () => {
    fetchMock.mockImplementation(() => Promise.resolve(unhealthy()))
    await renderApp()
    expect(screen.getByRole('status')).toHaveTextContent('Database unavailable')
    fetchMock.mockImplementation(() => Promise.resolve(healthy()))
    await userEvent.click(screen.getByRole('button', { name: 'Check again' }))
    expect(await screen.findByText('Backend connected')).toBeInTheDocument()
  })
})

describe('Garmin status', () => {
  const answerWith = (respond: () => Promise<Response>) =>
    fetchMock.mockImplementation((url) =>
      url === '/api/v1/integrations/garmin/status' ? respond() : Promise.resolve(healthy()),
    )
  const section = () => screen.getByRole('region', { name: 'Garmin integration' })

  it.each([
    ['disabled', 'Turned off'],
    ['not_configured', 'Not configured'],
    ['configuration_invalid', 'Configuration invalid'],
    ['live_unverified', 'Set up, but never verified'],
  ])('shows %s and never claims a connection', async (status, label) => {
    answerWith(() => Promise.resolve(Response.json({ status, live_verified: false })))
    await renderApp('/settings')
    expect(await within(section()).findByText(label)).toBeInTheDocument()
    expect(within(section()).getByText('Not verified')).toBeInTheDocument()
    expect(within(section()).getByText(/only been tested with synthetic/)).toBeInTheDocument()
    expect(section()).not.toHaveTextContent(/\bconnected\b/i)
    expect(within(section()).queryByRole('button')).not.toBeInTheDocument()
    expect(within(section()).queryByRole('textbox')).not.toBeInTheDocument()
  })

  it.each([
    ['a failed request', () => Promise.reject(new TypeError('Failed to fetch'))],
    ['a server error', () => Promise.resolve(Response.json({ status: 'disabled' }, { status: 500 }))],
    ['an unknown state', () => Promise.resolve(Response.json({ status: 'connected' }))],
    ['a null body', () => Promise.resolve(Response.json(null))],
  ])('shows an unknown state after %s', async (_, respond) => {
    answerWith(respond)
    await renderApp('/settings')
    expect(await within(section()).findByText('Unknown')).toBeInTheDocument()
    expect(screen.getByRole('status')).toHaveTextContent('Backend connected')
  })
})

it('says how to sign in when the backend asks for it', async () => {
  const error = { code: 'signed_out', message: 'x' }
  fetchMock.mockImplementation((url) =>
    Promise.resolve(
      url === '/api/v1/health' ? healthy() : Response.json({ error }, { status: 401 }),
    ),
  )
  await renderApp('/settings')
  for (const name of ['Garmin integration', 'Synchronization']) {
    const section = screen.getByRole('region', { name })
    expect(await within(section).findByText(/Run: make open/)).toBeInTheDocument()
  }
  expect(screen.getByRole('status')).toHaveTextContent('Backend connected')
})

describe('honest presentation', () => {
  it('labels the demonstration chart and its missing days', async () => {
    await renderApp()
    const demo = screen.getByRole('region', { name: /Example chart/ })
    expect(within(demo).getByText('Synthetic data')).toBeInTheDocument()
    expect(within(demo).getByText(/not your measurements/)).toBeInTheDocument()
    expect(within(demo).getAllByText('Missing')).toHaveLength(4)
    expect(await within(demo).findByTestId('chart')).toBeInTheDocument()
  })

  it.each(['/', '/settings'])('shows external services as not connected on %s', async (path) => {
    await renderApp(path)
    const services = screen.getByRole('region', { name: 'External services' })
    expect(within(services).getAllByText(/Not connected/)).toHaveLength(2)
  })

  it.each(plannedModules)('marks $title as not built, with no controls', async (module) => {
    await renderApp(module.path)
    const main = within(screen.getByRole('main'))
    expect(main.getByRole('heading', { name: 'Not built yet' })).toBeInTheDocument()
    expect(main.getByText(`Planned for ${module.milestone}`)).toBeInTheDocument()
    expect(main.queryByRole('button')).not.toBeInTheDocument()
    expect(main.queryByText(/connected/i)).not.toBeInTheDocument()
  })
})

describe('synchronization status', () => {
  const nothing: SyncStatus = {
    state: 'never_run',
    reason: null,
    settings_valid: true,
    last_run: null,
    last_success_at: null,
    domains: (
      ['activity_list', 'daily_summary', 'sleep_daily', 'hrv_daily', 'weight'] as const
    ).map((operation) => ({
      operation,
      last_read_at: null,
      newest_day_read: null,
      days_complete: 0,
      days_empty: 0,
      days_partial: 0,
      days_failed: 0,
      windows_open: 0,
      days_overdue: 0,
      refused: false,
      availability: 'available',
    })),
    backfill: { state: 'not_configured', history_start: null, days_total: 0, days_done: 0 },
    activities: {
      stored: 0,
      with_detail: 0,
      with_file: 0,
      without_file: 0,
      details_overdue: 0,
      details_refused: false,
      files_overdue: 0,
      files_refused: false,
    },
    recordings: {
      verified: 0,
      partially_verified: 0,
      review_required: 0,
      conflict: 0,
      unsupported: 0,
      unchecked: 0,
      outdated: 0,
    },
    work: { ready: 0, waiting: 0, running: 0, failed: 0, review: 0 },
    outdated_interpretations: 0,
    absent_records: 0,
    budgets: [
      { category: 'requests', hour_left: 150, hour_limit: 150, day_left: 500, day_limit: 500 },
    ],
    cooldown_until: null,
    cooldown_reason: null,
    credential_refused: false,
    recovery_unverified: false,
    excluded_domains: [],
    outdated_time_zones: 0,
  }
  const run: SyncStatus['last_run'] = {
    mode: 'full',
    started_at: '2030-06-15T12:00:00Z',
    finished_at: '2030-06-15T12:05:00Z',
    work_completed: 5,
    work_failed: 0,
    requests: 41,
  }
  const show = async (status: Partial<SyncStatus> | (() => Promise<Response>)) => {
    fetchMock.mockImplementation((url) => {
      if (url !== '/api/v1/sync/status') return Promise.resolve(healthy())
      return typeof status === 'function'
        ? status()
        : Promise.resolve(Response.json({ ...nothing, ...status }))
    })
    await renderApp('/settings')
    const section = screen.getByRole('region', { name: 'Synchronization' })
    await within(section).findByText(/Latest run|Unknown/)
    return section
  }

  it('says that nothing has run, and that Garmin is not read yet', async () => {
    const section = await show({})
    expect(section).toHaveTextContent('Latest runNever run')
    expect(section).toHaveTextContent('Last successNever')
    expect(section).toHaveTextContent('HistoryNot configured The earliest day is not set')
    expect(section).toHaveTextContent('Reading from Garmin is not enabled')
    expect(section).not.toHaveTextContent('Needs attention')
    expect(within(section).getAllByRole('row')).toHaveLength(6)
  })

  it('names what the owner has excluded and what is not available', async () => {
    const section = await show({
      excluded_domains: ['body', 'hrv'],
      recovery_unverified: true,
      outdated_time_zones: 2,
      domains: nothing.domains.map((domain, i) => ({
        ...domain,
        availability:
          (['available', 'temporarily_unavailable', 'refused', 'excluded'] as const)[i] ??
          'available',
      })),
    })
    expect(section).toHaveTextContent('ExcludedBody, HRV A success says nothing about these')
    expect(section).toHaveTextContent('Stopped after a restoration')
    expect(section).toHaveTextContent('2 activities with local times from other time zone tables')
    for (const text of ['Not available for now', 'Refused by Garmin', 'Excluded by you']) {
      expect(within(section).getByRole('cell', { name: text })).toBeInTheDocument()
    }
  })

  it.each([
    ['running', 'Running now'],
    ['finished', 'Finished'],
    ['suspended', 'Paused at a limit'],
    ['failed', 'Failed'],
    ['cancelled', 'Stopped by you'],
    ['interrupted', 'Interrupted'],
  ] as const)('shows the state %s', async (state, text) => {
    const section = await show({
      state,
      last_run: run,
      reason: state === 'suspended' ? 'budget' : null,
    })
    expect(section).toHaveTextContent(`Latest run${text}`)
    expect(section).toHaveTextContent('41 requests')
    // A run that has ended is not a success by itself.
    expect(section).toHaveTextContent('Last successNever')
  })

  it('shows partial coverage, limits and a pause as they are', async () => {
    const [first, ...others] = nothing.domains
    const section = await show({
      state: 'suspended',
      reason: 'cooldown',
      last_run: run,
      domains: [
        {
          ...first!,
          newest_day_read: '2030-06-15',
          days_complete: 14,
          days_empty: 9,
          days_partial: 3,
          days_failed: 2,
        },
        ...others,
      ],
      backfill: {
        state: 'in_progress',
        history_start: '2020-01-01',
        days_total: 1000,
        days_done: 250,
      },
      budgets: [{ category: 'files', hour_left: 0, hour_limit: 30, day_left: 70, day_limit: 100 }],
      cooldown_until: '2030-06-15T13:00:00Z',
      cooldown_reason: 'rate_limited',
    })
    expect(within(section).getByRole('row', { name: /^Activities/ })).toHaveTextContent(
      'Activities2030-06-1514932',
    )
    expect(section).toHaveTextContent('In progress 250 of 1,000 days since 2020-01-01')
    expect(section).toHaveTextContent('files: 0 this hour, 70 today')
    expect(section).toHaveTextContent('rate limited')
  })

  it('lists what needs the owner', async () => {
    const section = await show({
      settings_valid: false,
      credential_refused: true,
      domains: nothing.domains.map((domain) => ({
        ...domain,
        refused: domain.operation === 'hrv_daily',
      })),
      activities: { ...nothing.activities, details_refused: true, files_refused: true },
      absent_records: 1,
      outdated_interpretations: 2,
      work: { ...nothing.work, failed: 1, review: 1 },
      recordings: {
        ...nothing.recordings,
        conflict: 1,
        review_required: 1,
        unsupported: 1,
        outdated: 1,
      },
    })
    expect(within(section).getByRole('heading', { name: 'Needs attention' })).toBeVisible()
    expect(
      within(section)
        .getAllByRole('listitem')
        .map((item) => item.textContent),
    ).toEqual([
      'The settings file is not valid. Check the server log.',
      'Garmin refused the API key.',
      'HRV: Garmin refuses the requests. Nothing is read.',
      'Details of activities: Garmin refuses the requests. Nothing is read.',
      'Original files: Garmin refuses the requests. Nothing is read.',
      '1 task failed and will not be repeated soon unless you ask.',
      '1 task needs a decision.',
      '1 recording quarantined, because the file contradicts its activity.',
      '2 recordings withheld.',
      '1 activity with an outdated recording.',
      '2 value sets out of date, because new data could not be used.',
      '1 record not found at Garmin in the last checks. Nothing was deleted here.',
    ])
  })

  it.each([
    ['a failed connection', () => Promise.reject(new TypeError('offline'))],
    [
      'an error',
      () => Promise.resolve(Response.json({ error: { code: 'internal_error' } }, { status: 500 })),
    ],
    ['something else', () => Promise.resolve(new Response('<html>'))],
  ])('says that it does not know after %s', async (_, respond) => {
    const section = await show(respond)
    expect(section).toHaveTextContent('Unknown. The backend did not answer.')
    expect(section).not.toHaveTextContent('Never run')
  })
})
