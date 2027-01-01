import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

import { expect, test } from '@playwright/test'

const directory = process.env.SUPERSET_E2E_DIR ?? ''

test('the page beside the database signs this browser in, through the local proxy', async ({
  page,
  context,
}) => {
  await page.goto(pathToFileURL(join(directory, 'e2e.sqlite.sign-in.html')).href)
  await expect(page).toHaveURL('/')
  // No part of the page can read the cookie, and no address has the key.
  expect(await page.evaluate(() => document.cookie)).toBe('')
  const cookies = await context.cookies()
  expect(cookies).toMatchObject([
    { name: 'superset_session', httpOnly: true, sameSite: 'Strict', expires: -1, path: '/api' },
  ])
  await page.goto('/settings')
  await expect(page.getByRole('region', { name: 'Synchronization' })).toContainText('Never run')
  await context.storageState({ path: join(directory, 'session.json') })
})
