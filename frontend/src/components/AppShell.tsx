import { useEffect, useRef, useState } from 'react'
import { NavLink, Outlet, useLocation, useOutletContext } from 'react-router'

import { useBackendState, type BackendConnection } from '../hooks/useBackendState'
import { destinations } from '../navigation'
import { BackendStatus } from './BackendStatus'
import { ThemeControl } from './ThemeControl'

export function AppShell() {
  const backend = useBackendState()
  const { pathname } = useLocation()
  const [menuOpen, setMenuOpen] = useState(false)
  const main = useRef<HTMLElement>(null)
  const previousPath = useRef(pathname)

  // After navigating, move focus to the new page so keyboard and screen-reader
  // users do not stay in the menu.
  useEffect(() => {
    if (previousPath.current === pathname) return
    previousPath.current = pathname
    main.current?.focus()
    window.scrollTo(0, 0)
  }, [pathname])

  return (
    <div className="shell">
      <a className="skip-link" href="#main">
        Skip to content
      </a>
      <header className="sidebar" data-open={menuOpen}>
        <div className="sidebar-top">
          <span className="wordmark">superset.</span>
          <button
            type="button"
            className="menu-button"
            aria-expanded={menuOpen}
            aria-controls="menu"
            onClick={() => setMenuOpen(!menuOpen)}
          >
            {menuOpen ? 'Close' : 'Menu'}
          </button>
        </div>
        <div id="menu" className="menu">
          <nav aria-label="Main">
            <ul>
              {destinations.map(({ path, title }) => (
                <li key={path}>
                  <NavLink to={path} end={path === '/'} onClick={() => setMenuOpen(false)}>
                    {title}
                  </NavLink>
                </li>
              ))}
            </ul>
          </nav>
          <ThemeControl />
        </div>
        <BackendStatus state={backend.state} />
      </header>
      <main id="main" ref={main} tabIndex={-1}>
        <Outlet context={backend} />
      </main>
    </div>
  )
}

export function useBackendConnection() {
  return useOutletContext<BackendConnection>()
}
