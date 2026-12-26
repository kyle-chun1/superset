import { renameSync } from 'node:fs'
import { join } from 'node:path'

import { expect, test } from '@playwright/test'

const output = process.env.SUPERSET_SCREENSHOTS
const directory = process.env.SUPERSET_E2E_DIR
if (!output || !directory) throw new Error('Run this with "make screenshots"')

const viewports = {
  desktop: { width: 1440, height: 900 },
  tablet: { width: 768, height: 1024 },
  mobile: { width: 390, height: 844 },
}

test('capture milestone screenshots', async ({ page }) => {
  const save = (name: string) => page.screenshot({ path: join(output, `${name}.png`) })
  const status = page.getByRole('status')
  const line = page.locator('.chart svg path[fill="none"][stroke-width="2"]')

  for (const theme of ['light', 'dark'] as const) {
    await page.emulateMedia({ colorScheme: theme })
    for (const [name, viewport] of Object.entries(viewports)) {
      await page.setViewportSize(viewport)
      await page.goto('/')
      await expect(status).toHaveText('Backend connected')
      await expect(line).toBeVisible()
      await save(`overview-${name}-${theme}`)
    }
  }

  await page.getByRole('button', { name: 'Menu' }).click()
  await save('navigation-mobile-dark')

  await page.setViewportSize(viewports.desktop)
  await page.goto('/strength')
  await expect(status).toHaveText('Backend connected')
  await save('planned-module-desktop-dark')

  await page.goto('/settings')
  await expect(page.getByRole('region', { name: 'Garmin integration' })).toContainText('Turned off')
  await save('settings-desktop-dark')

  const database = join(directory, 'e2e.sqlite')
  renameSync(database, `${database}.hidden`)
  try {
    await page.goto('/')
    await expect(status).toHaveText('Database unavailable')
    await expect(line).toBeVisible()
    await save('backend-unavailable-desktop-dark')
  } finally {
    renameSync(`${database}.hidden`, database)
  }
})
