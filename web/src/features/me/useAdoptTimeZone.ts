import { useEffect, useRef } from 'react'
import { browserZone } from './timeZones'
import { usePreferences, useUpdatePreferences } from './usePreferences'

/**
 * Saves the browser's zone once when the user has none and setup is finished or skipped. Never replaces a
 * saved zone, UTC included; the server ignores it anyway once a zone is stored. A failed save is silent
 * and not retried until the next load.
 */
export function useAdoptTimeZone(): void {
  const prefs = usePreferences()
  const { mutate } = useUpdatePreferences()
  const tried = useRef(false)
  const data = prefs.data
  useEffect(() => {
    if (tried.current || !data) return
    if (data.timezone != null || data.setup_completed_at == null) return
    const zone = browserZone()
    if (!zone) return
    tried.current = true
    mutate({ device_timezone: zone })
  }, [data, mutate])
}
