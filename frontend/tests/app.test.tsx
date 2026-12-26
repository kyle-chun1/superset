import { act, render, screen, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { MemoryRouter } from 'react-router'
import { beforeEach, describe, expect, it, vi } from 'vitest'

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
      expect(document.title).toBe(`${title} · Superset`)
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
