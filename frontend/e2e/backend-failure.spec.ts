import { renameSync } from 'node:fs'
import { join } from 'node:path'

import { expect, test } from '@playwright/test'

const directory = process.env.SUPERSET_E2E_DIR
if (!directory) throw new Error('SUPERSET_E2E_DIR is not set')
const database = join(directory, 'e2e.sqlite')
const hidden = join(directory, 'hidden.sqlite')

// A real failure: the database file disappears while the real backend runs.
test('presents a database failure and recovers from it', async ({ page }) => {
  await page.goto('/')
  await expect(page.getByRole('status')).toHaveText('Backend connected')

  renameSync(database, hidden)
  try {
    const response = page.waitForResponse('**/api/v1/health')
    await page.getByRole('button', { name: 'Check again' }).click()
    expect((await response).status()).toBe(503)
    await expect(page.getByRole('status')).toHaveText('Database unavailable')
    await expect(page.getByText(/cannot use its database/)).toBeVisible()
  } finally {
    renameSync(hidden, database)
  }

  await page.getByRole('button', { name: 'Check again' }).click()
  await expect(page.getByRole('status')).toHaveText('Backend connected')
})
