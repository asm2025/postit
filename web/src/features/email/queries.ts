import { useMutation, useQuery } from '@tanstack/react-query'
import { useEffect, useState } from 'react'
import { useApi } from '@/api/ApiContext'
import { unwrap } from '@/api/client'
import { ApiError } from '@/api/errors'
import type { components } from '@/api/schema'
import { sleep, useClock } from '@/lib/clock'
import { useWsKey } from '@/workspace/keys'
import type { EmailDocument } from './blocks'

export type EmailPreviewData = components['schemas']['EmailPreviewDto']

/** A change is previewed this long after the last one; D4b's re-validation waits 800 ms, so the two never line up. */
export const PREVIEW_DELAY_MS = 600

/** Never sent to the server again after this long without a change: a preview of the same document is reused. */
const PREVIEW_STALE_MS = 60_000

/** How long a rendered preview no screen shows is kept: each pause in typing caches a whole render. */
const PREVIEW_GC_MS = 30_000

/**
 * The email as one recipient would get it, through the account's own renderer. The first preview runs at once; a
 * change runs 600 ms after the last one (timed through the clock seam), so typing sends nothing, and an answer for an
 * older document is never shown (each document has its own key). The last preview that worked stays on screen while
 * the next loads or fails. A `429` (the preview's own bucket) pauses the requests until `Retry-After` has passed, then
 * sends the latest document.
 */
export function usePreview(account: string, doc: EmailDocument, options: Record<string, unknown>) {
  const api = useApi()
  const clock = useClock()
  const key = useWsKey()
  const wanted = JSON.stringify({ doc, options })
  // What the query runs on: `wanted` once typing has stopped.
  const [settled, setSettled] = useState(wanted)
  const [pause, setPause] = useState<{ from: number; until: number } | null>(null)
  const [last, setLast] = useState<EmailPreviewData | null>(null)

  useEffect(() => {
    if (settled === wanted) return
    const controller = new AbortController()
    sleep(clock, PREVIEW_DELAY_MS, controller.signal).then(
      () => {
        setSettled(wanted)
      },
      () => undefined,
    )
    return () => {
      controller.abort()
    }
  }, [wanted, settled, clock])

  // The clock ticks only while a pause runs, so a shown preview is not rendered again every second.
  const [now, setNow] = useState(() => clock.now())
  useEffect(() => {
    if (pause === null) return
    return clock.subscribe(() => {
      const t = clock.now()
      setNow(t)
      if (t >= pause.until) setPause(null)
    }, 1000)
  }, [clock, pause])
  const paused = pause !== null && now < pause.until

  const query = useQuery({
    queryKey: key('email', 'preview', account, settled),
    queryFn: async () => {
      const body = JSON.parse(settled) as { doc: EmailDocument; options: Record<string, never> }
      try {
        return await unwrap(
          api.POST('/api/v1/accounts/{id}/email-preview', {
            params: { path: { id: account } },
            body: { email: body.doc, options: body.options },
          }),
        )
      } catch (e) {
        if (e instanceof ApiError && e.status === 429) {
          const from = clock.now()
          setPause({ from, until: from + (e.retryAfter ?? 1) * 1000 })
        }
        throw e
      }
    },
    enabled: !paused,
    staleTime: PREVIEW_STALE_MS,
    gcTime: PREVIEW_GC_MS,
    refetchOnWindowFocus: false,
    retry: (count, e) => !(e instanceof ApiError && e.status < 500) && count < 1,
  })

  if (query.data && query.data !== last) setLast(query.data)

  const error = query.error instanceof ApiError && query.error.status === 429 ? null : query.error
  return {
    preview: query.data ?? last,
    loading: query.isFetching,
    error,
    pausedSeconds: pause !== null && paused ? Math.ceil((pause.until - Math.max(now, pause.from)) / 1000) : 0,
  }
}

/** Sends the document once to the signed-in user's own verified address. `204` carries no body. */
export function useTestSend(account: string) {
  const api = useApi()
  return useMutation({
    mutationFn: async (email: EmailDocument): Promise<void> => {
      const { error, response } = await api.POST('/api/v1/accounts/{id}/test-email', {
        params: { path: { id: account } },
        body: { email },
      })
      if (error !== undefined || !response.ok) {
        const retry = Number(response.headers.get('Retry-After'))
        throw ApiError.from(response.status, error, Number.isFinite(retry) && retry > 0 ? retry : undefined)
      }
    },
  })
}
