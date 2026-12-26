import { useId } from 'react'

import { themePreferences, useTheme } from '../hooks/theme'

const labels = { system: 'System', light: 'Light', dark: 'Dark' }

export function ThemeControl() {
  const { preference, setPreference } = useTheme()
  const name = useId()

  return (
    <fieldset className="segmented">
      <legend>Theme</legend>
      <div className="segmented-options">
        {themePreferences.map((option) => (
          <label key={option}>
            <input
              type="radio"
              name={name}
              value={option}
              checked={preference === option}
              onChange={() => setPreference(option)}
            />
            <span>{labels[option]}</span>
          </label>
        ))}
      </div>
    </fieldset>
  )
}
