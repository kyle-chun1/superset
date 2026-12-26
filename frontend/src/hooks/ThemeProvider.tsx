import { useLayoutEffect, useMemo, useState, useSyncExternalStore, type ReactNode } from 'react'

import { ThemeContext, themePreferences, type ThemePreference } from './theme'

const STORAGE_KEY = 'superset.theme'
const DARK_QUERY = '(prefers-color-scheme: dark)'

// Storage can throw when the browser blocks it. The theme then still works for
// the current visit.
function readPreference(): ThemePreference {
  try {
    const stored = localStorage.getItem(STORAGE_KEY)
    return themePreferences.find((option) => option === stored) ?? 'system'
  } catch {
    return 'system'
  }
}

function storePreference(preference: ThemePreference) {
  try {
    localStorage.setItem(STORAGE_KEY, preference)
  } catch {
    // See readPreference.
  }
}

function subscribeToSystemTheme(onChange: () => void) {
  const query = matchMedia(DARK_QUERY)
  query.addEventListener('change', onChange)
  return () => query.removeEventListener('change', onChange)
}

export function ThemeProvider({ children }: { children: ReactNode }) {
  const [preference, setPreferenceState] = useState(readPreference)
  const systemIsDark = useSyncExternalStore(
    subscribeToSystemTheme,
    () => matchMedia(DARK_QUERY).matches,
  )
  const systemTheme = systemIsDark ? 'dark' : 'light'
  const theme = preference === 'system' ? systemTheme : preference

  useLayoutEffect(() => {
    document.documentElement.dataset.theme = theme
  }, [theme])

  const value = useMemo(
    () => ({
      preference,
      theme,
      setPreference: (next: ThemePreference) => {
        setPreferenceState(next)
        storePreference(next)
      },
    }),
    [preference, theme],
  )
  return <ThemeContext value={value}>{children}</ThemeContext>
}
