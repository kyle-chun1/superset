import { Route, Routes } from 'react-router'

import { AppShell } from './components/AppShell'
import { ThemeProvider } from './hooks/ThemeProvider'
import { plannedModules } from './navigation'
import { NotFoundPage } from './pages/NotFoundPage'
import { OverviewPage } from './pages/OverviewPage'
import { PlannedModulePage } from './pages/PlannedModulePage'
import { SettingsPage } from './pages/SettingsPage'

export function App() {
  return (
    <ThemeProvider>
      <Routes>
        <Route element={<AppShell />}>
          <Route index element={<OverviewPage />} />
          {plannedModules.map((module) => (
            <Route
              key={module.path}
              path={module.path}
              element={<PlannedModulePage module={module} />}
            />
          ))}
          <Route path="/settings" element={<SettingsPage />} />
          <Route path="*" element={<NotFoundPage />} />
        </Route>
      </Routes>
    </ThemeProvider>
  )
}
