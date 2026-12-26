import react from '@vitejs/plugin-react'
import { loadEnv } from 'vite'
import { defineConfig } from 'vitest/config'

export default defineConfig(({ mode }) => {
  // Same variables and .env file as the backend. They stay in this config:
  // only VITE_-prefixed variables ever reach the browser bundle.
  const env = loadEnv(mode, '..', 'SUPERSET_')

  return {
    plugins: [react()],
    server: {
      host: '127.0.0.1',
      port: Number(env.SUPERSET_FRONTEND_PORT ?? 5173),
      strictPort: true,
      // Proxying keeps the browser on one origin, so the API needs no CORS.
      proxy: { '/api': `http://127.0.0.1:${env.SUPERSET_PORT ?? 8000}` },
    },
    // ECharts is about 500 kB on its own. It is loaded only by pages with charts.
    build: { chunkSizeWarningLimit: 600 },
    test: {
      environment: 'jsdom',
      include: ['tests/**/*.test.{ts,tsx}'],
      setupFiles: 'tests/setup.ts',
      restoreMocks: true,
      unstubGlobals: true,
    },
  }
})
