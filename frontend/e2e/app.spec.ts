import { expect, test, type Page } from '@playwright/test'

import { destinations } from '../src/navigation'

const problems: string[] = []

test.use({ colorScheme: 'light' })

test.beforeEach(({ page }) => {
  problems.length = 0
  page.on('pageerror', (error) => problems.push(error.message))
  page.on('console', (message) => {
    if (['error', 'warning'].includes(message.type())) problems.push(message.text())
  })
  page.on('request', (request) => {
    if (new URL(request.url()).hostname !== '127.0.0.1') problems.push(`external: ${request.url()}`)
  })
})

test.afterEach(() => {
  expect(problems, 'console problems or external requests').toEqual([])
})

async function openMenu(page: Page) {
  const button = page.getByRole('button', { name: 'Menu' })
  if (await button.isVisible()) await button.click()
}

const horizontalOverflow = (page: Page) =>
  page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth)

test('talks to the real backend and draws the synthetic chart', async ({ page, request }) => {
  const health = await request.get('/api/v1/health')
  expect(health.status()).toBe(200)
  expect(await health.json()).toEqual({ status: 'ok', database: 'ok' })

  await page.goto('/')
  await expect(page.getByRole('status')).toHaveText('Backend connected')
  await expect(page.getByText('Synthetic data', { exact: true })).toBeVisible()
  // The data line is broken by missing days, so it starts more than one subpath.
  const line = page.locator('.chart svg path[stroke="#2563eb"][fill="none"]')
  await expect(line).toBeVisible()
  expect((await line.getAttribute('d'))?.match(/M/g)?.length).toBe(4)
})

test('shows the real state of synchronization, which has never run', async ({ page, request }) => {
  const status = await request.get('/api/v1/sync/status')
  expect(status.status()).toBe(200)
  expect(await status.json()).toMatchObject({
    state: 'never_run',
    last_run: null,
    last_success_at: null,
    backfill: { state: 'not_configured', days_done: 0 },
  })
  await page.goto('/settings')
  const sync = page.getByRole('region', { name: 'Synchronization' })
  await expect(sync).toContainText('Never run')
  await expect(sync).toContainText('The earliest day is not set')
  await expect(sync).toContainText('Reading from Garmin is not enabled')
  await expect(sync.getByRole('row')).toHaveCount(6)
  // Nothing sticks out of the page at any size.
  expect(
    await page.evaluate(
      () => document.documentElement.scrollWidth <= document.documentElement.clientWidth,
    ),
  ).toBe(true)
})

test('shows the real Garmin setup state, which is off', async ({ page, request }) => {
  const status = await request.get('/api/v1/integrations/garmin/status')
  expect(status.status()).toBe(200)
  expect(await status.json()).toEqual({ status: 'disabled', live_verified: false })

  await page.goto('/settings')
  const garmin = page.getByRole('region', { name: 'Garmin integration' })
  await expect(garmin).toContainText('Turned off')
  await expect(garmin).toContainText('Not verified')
})

test('shows a value or an explicit gap when hovering the chart', async ({ page }) => {
  await page.goto('/')
  const gridline = page.locator('.chart svg path[stroke="#dddfe3"]').first()
  await gridline.waitFor({ state: 'attached' })
  await page.locator('.chart').scrollIntoViewIfNeeded()
  const plot = await gridline.boundingBox()
  if (!plot) throw new Error('The chart has no plot area')

  const hoverDay = (day: number) =>
    page.mouse.move(plot.x + (plot.width * day) / 41, plot.y - 60, { steps: 3 })
  await hoverDay(1)
  await expect(page.locator('.chart')).toContainText('166.3 lb')
  await hoverDay(23)
  await expect(page.locator('.chart')).toContainText('No measurement')
})

test('reaches every destination without horizontal overflow', async ({ page }) => {
  await page.goto('/')
  for (const { path, title } of destinations) {
    await openMenu(page)
    await page.getByRole('link', { name: title, exact: true }).click()
    await expect(page).toHaveURL(path)
    await expect(page).toHaveTitle(`${title} · Superset`)
    await expect(page.getByRole('heading', { level: 1 })).toBeInViewport()
    expect(await horizontalOverflow(page), title).toBeLessThanOrEqual(0)
  }
})

test('works from the keyboard', async ({ page }) => {
  await page.goto('/running')
  await page.keyboard.press('Tab')
  await expect(page.getByRole('link', { name: 'Skip to content' })).toBeFocused()
  await page.keyboard.press('Enter')
  await expect(page.getByRole('main')).toBeFocused()
})

test('keeps the keyboard focus on the button that checks the backend', async ({ page }) => {
  await page.goto('/')
  await expect(page.getByRole('status')).toHaveText('Backend connected')
  // Held back, so that the button is seen while it waits.
  let release = () => {}
  const held = new Promise<void>((resolve) => (release = resolve))
  let requests = 0
  await page.route('**/api/v1/health', async (route) => {
    requests += 1
    await held
    await route.continue()
  })
  const button = page.getByRole('button', { name: 'Check again' })
  await button.focus()
  await page.keyboard.press('Enter')
  await expect(page.getByRole('status')).toHaveText('Checking backend…')
  await expect(button).toBeDisabled()
  await expect(button).toBeFocused()
  // Pressed again while it waits, it asks nothing more.
  await page.keyboard.press('Enter')
  release()
  await expect(page.getByRole('status')).toHaveText('Backend connected')
  await expect(button).toBeFocused()
  expect(requests).toBe(1)
})

test('applies themes and keeps the choice after a reload', async ({ page }) => {
  const background = () => page.evaluate(() => getComputedStyle(document.body).backgroundColor)
  const dark = 'rgb(16, 17, 19)'
  const light = 'rgb(245, 246, 247)'

  await page.emulateMedia({ colorScheme: 'dark' })
  await page.goto('/')
  await expect.poll(background).toBe(dark)
  await page.emulateMedia({ colorScheme: 'light' })
  await expect.poll(background).toBe(light)

  await openMenu(page)
  await page.getByRole('radio', { name: 'Dark' }).check()
  await expect.poll(background).toBe(dark)
  await page.reload()
  await expect.poll(background).toBe(dark)
  await openMenu(page)
  await expect(page.getByRole('radio', { name: 'Dark' })).toBeChecked()
})
