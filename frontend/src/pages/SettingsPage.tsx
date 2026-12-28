import { ExternalServices } from '../components/ExternalServices'
import { GarminStatus } from '../components/GarminStatus'
import { PageHeader } from '../components/PageHeader'
import { SyncStatus } from '../components/SyncStatus'
import { useTheme } from '../hooks/theme'

export function SettingsPage() {
  const { preference, theme } = useTheme()
  return (
    <>
      <PageHeader title="Settings" summary="Preferences and connections for this installation." />
      <section className="panel" aria-labelledby="appearance-heading">
        <h2 id="appearance-heading">Appearance</h2>
        <p>
          {preference === 'system'
            ? `Following your system setting, currently ${theme}.`
            : `Always ${theme}.`}{' '}
          Change it with the theme control in the menu. The choice is saved in this browser.
        </p>
      </section>
      <ExternalServices />
      <GarminStatus />
      <SyncStatus />
      <section className="panel" aria-labelledby="later-heading">
        <h2 id="later-heading">Not built yet</h2>
        <p>Display units, export and backup management come in later milestones.</p>
      </section>
    </>
  )
}
