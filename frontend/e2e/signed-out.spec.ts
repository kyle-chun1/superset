import { expect, test } from '@playwright/test'

const sensitive = ['/api/v1/sync/status', '/api/v1/integrations/garmin/status']

test('without a session the proxy gives only the health', async ({ page, request }) => {
  expect((await request.get('/api/v1/health')).status()).toBe(200)
  for (const path of sensitive) {
    for (const headers of [
      {},
      { Cookie: `superset_session=${'0'.repeat(64)}` },
      { Authorization: `Bearer ${'0'.repeat(64)}` },
    ] as Record<string, string>[]) {
      const answer = await request.get(path, { headers })
      expect(answer.status()).toBe(401)
      expect(await answer.json()).toMatchObject({ error: { code: 'signed_out' } })
    }
  }
  const wrong = await request.post('/api/v1/session', { form: { key: '0'.repeat(64) } })
  expect(wrong.status()).toBe(401)
  expect(wrong.headers()['set-cookie']).toBeUndefined()

  await page.goto('/')
  await expect(page.getByRole('status')).toHaveText('Backend connected')
  await page.goto('/settings')
  for (const name of ['Synchronization', 'Garmin integration']) {
    await expect(page.getByRole('region', { name })).toContainText('Run: make open')
  }
})
