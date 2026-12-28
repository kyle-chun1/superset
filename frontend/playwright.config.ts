import { mkdtempSync, realpathSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

import { defineConfig } from '@playwright/test'

// Playwright loads this file again in every worker, so the directory is passed
// on through the environment.
process.env.SUPERSET_E2E_DIR ??= realpathSync(mkdtempSync(join(tmpdir(), 'superset-e2e-')))

// Different ports from development, so both can run at once.
const BACKEND_PORT = '8765'
const FRONTEND_PORT = '5765'
const env = {
  SUPERSET_ENV: 'test',
  SUPERSET_HOST: '127.0.0.1',
  SUPERSET_PORT: BACKEND_PORT,
  SUPERSET_FRONTEND_PORT: FRONTEND_PORT,
  // Overrides anything the shell or .env says. Tests never use the real integration.
  SUPERSET_GARMIN_ENABLED: 'false',
  SUPERSET_GARMIN_API_KEY_FILE: '',
  SUPERSET_SYNC_SETTINGS_FILE: '',
  SUPERSET_DB_PATH: join(process.env.SUPERSET_E2E_DIR, 'e2e.sqlite'),
}
const baseURL = `http://127.0.0.1:${FRONTEND_PORT}`

export default defineConfig({
  testDir: 'e2e',
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  reporter: process.env.CI ? [['list'], ['html', { open: 'never' }]] : 'list',
  use: { baseURL, browserName: 'chromium', trace: 'retain-on-failure' },
  projects: [
    { name: 'desktop', testMatch: 'app.spec.ts', use: { viewport: { width: 1440, height: 900 } } },
    { name: 'tablet', testMatch: 'app.spec.ts', use: { viewport: { width: 768, height: 1024 } } },
    {
      name: 'mobile',
      testMatch: 'app.spec.ts',
      use: { viewport: { width: 390, height: 844 }, hasTouch: true, isMobile: true },
    },
    // Breaks the shared backend on purpose, so it runs after everything else.
    {
      name: 'backend-failure',
      testMatch: 'backend-failure.spec.ts',
      dependencies: ['desktop', 'tablet', 'mobile'],
    },
    // Evidence for milestone reports, not a test: "make screenshots".
    ...(process.env.SUPERSET_SCREENSHOTS
      ? [{ name: 'screenshots', testMatch: 'screenshots.ts' }]
      : []),
  ],
  webServer: [
    {
      command: 'Rscript plumber.R',
      cwd: '../backend',
      url: `http://127.0.0.1:${BACKEND_PORT}/api/v1/health`,
      env,
      reuseExistingServer: false,
    },
    { command: 'npm run dev', url: baseURL, env, reuseExistingServer: false },
  ],
})
