import { useCallback, useEffect, useRef, useState } from 'react'

import { fetchBackendState, type BackendState } from '../api/client'

const POLL_INTERVAL_MS = 30_000

export interface BackendConnection {
  state: BackendState | 'checking'
  recheck: () => void
}

export function useBackendState(): BackendConnection {
  const [state, setState] = useState<BackendConnection['state']>('checking')
  const latestRequest = useRef(0)

  const check = useCallback(async () => {
    const request = ++latestRequest.current
    const result = await fetchBackendState()
    // Ignore answers that a newer request has superseded.
    if (request === latestRequest.current) setState(result)
  }, [])

  useEffect(() => {
    void check()
    const timer = setInterval(() => void check(), POLL_INTERVAL_MS)
    return () => clearInterval(timer)
  }, [check])

  const recheck = useCallback(() => {
    setState('checking')
    void check()
  }, [check])

  return { state, recheck }
}
