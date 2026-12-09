import { useEffect, useRef, useState } from 'react'
import { sleep, useClock } from '@/lib/clock'
import type { useListParams } from '@/lib/listParams'

/** How long typing must pause before a filter is sent. */
export const SEARCH_DEBOUNCE_MS = 300

/**
 * A text filter kept in the URL: the box shows what is typed at once, and the URL (so the request) follows once
 * typing has stopped for 300 ms. The value is trimmed; empty removes it; the page goes back to 1.
 */
export function useUrlText(list: ReturnType<typeof useListParams>, key: string) {
  const clock = useClock()
  const url = list.get(key)
  const [draft, setDraft] = useState(url)
  // The URL value last seen, and the one this box last wrote: a change that is neither (Back, Forward, a link) is
  // adopted by the box, so the old text is not written back over it.
  const [seen, setSeen] = useState(url)
  const [written, setWritten] = useState<string | null>(null)
  if (url !== seen) {
    setSeen(url)
    if (url !== written && url !== draft.trim()) {
      setDraft(url)
      setWritten(null)
    }
  }
  // The latest `set`, so a filter changed while the timer runs is not overwritten with old parameters.
  const set = useRef(list.set)
  useEffect(() => {
    set.current = list.set
  })

  useEffect(() => {
    const next = draft.trim()
    if (next === url) return
    const controller = new AbortController()
    sleep(clock, SEARCH_DEBOUNCE_MS, controller.signal).then(
      () => {
        setWritten(next)
        set.current({ [key]: next || undefined })
      },
      () => undefined,
    )
    return () => {
      controller.abort()
    }
  }, [draft, url, key, clock])

  return [draft, setDraft] as const
}
