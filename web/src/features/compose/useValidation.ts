import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { useApi } from '@/api/ApiContext'
import { unwrap } from '@/api/client'
import { ApiError } from '@/api/errors'
import type { components } from '@/api/schema'
import { sleep, useClock, useNow } from '@/lib/clock'
import { useComposer } from './ComposerProvider'
import { isDirty, type ComposerState } from './state'

export type Validation = components['schemas']['ValidationDto']

/** After the first check, changes are checked again this long after the last one. */
export const RECHECK_MS = 800

/** The checked stamp after a `429`: never equal to a real stamp (a JSON array), so the held-back check runs again. */
const HELD_BACK = 'held-back'

function draftBody(state: ComposerState) {
  const { base } = state
  return {
    kind: 'post' as const,
    text: base.text,
    link: base.link,
    tags: base.tags,
    media: base.media.map((m, position) => ({ media_id: m.media_id, position, alt_text: m.alt_text })),
    disclose_ai_generated: base.disclose_ai_generated,
    campaign_id: base.campaign_id,
    targets: state.targets,
    overrides: Object.fromEntries(
      Object.entries(state.overrides)
        .filter(([account]) => state.targets.includes(account))
        .map(([account, o]) => [account, { patch: o.patch, options: o.options as never }]),
    ),
  }
}

/**
 * The composer's check: the server's own validation of the draft, run on demand and, once the user has checked
 * once, again 800 ms after the last change. A late answer for an older state is dropped. Both validate routes share
 * the publish bucket, so a `429` keeps the last result and pauses the automatic checks until `Retry-After` has passed.
 */
export function useValidation() {
  const api = useApi()
  const clock = useClock()
  const { state, current } = useComposer()
  const [result, setResult] = useState<Validation | null>(null)
  const [checking, setChecking] = useState(false)
  const [error, setError] = useState<unknown>(null)
  const [pausedUntil, setPausedUntil] = useState<number | null>(null)
  const latest = useRef(0)
  const checkedStamp = useRef<string | null>(null)
  const paused = useRef<number | null>(null)

  const stamp = useMemo(
    () => JSON.stringify([state.base, state.targets, state.overrides]),
    [state.base, state.targets, state.overrides],
  )

  const check = useCallback(async (): Promise<Validation | null> => {
    const now = current()
    const mine = ++latest.current
    checkedStamp.current = JSON.stringify([now.base, now.targets, now.overrides])
    setChecking(true)
    setError(null)
    try {
      const saved = now.postId !== null && !isDirty(now)
      const data = saved
        ? await unwrap(
            api.POST('/api/v1/posts/{id}/validate', { params: { path: { id: now.postId ?? '' } }, body: {} }),
          )
        : await unwrap(api.POST('/api/v1/posts/validate', { body: draftBody(now) }))
      if (mine !== latest.current) return null // a newer check owns the result
      setResult(data)
      return data
    } catch (e) {
      if (mine !== latest.current) return null
      if (e instanceof ApiError && e.status === 429) {
        // The last result stays; nothing is retried until the wait is over.
        const until = clock.now() + (e.retryAfter ?? 1) * 1000
        paused.current = until
        checkedStamp.current = HELD_BACK
        setPausedUntil(until)
      } else {
        setError(e)
      }
      return null
    } finally {
      if (mine === latest.current) setChecking(false)
    }
  }, [api, clock, current])

  // After the first check, a change is checked again once typing has stopped, and never while paused; a check held
  // back by a `429` runs again once the pause is over.
  useEffect(() => {
    if (checkedStamp.current === null || checkedStamp.current === stamp) return
    const controller = new AbortController()
    const wait = Math.max(RECHECK_MS, paused.current === null ? 0 : paused.current - clock.now())
    sleep(clock, wait, controller.signal).then(
      () => {
        void check()
      },
      () => undefined,
    )
    return () => {
      controller.abort()
    }
  }, [stamp, clock, check, pausedUntil])

  const now = useNow(1000)
  const pausedSeconds = pausedUntil !== null && pausedUntil > now ? Math.ceil((pausedUntil - now) / 1000) : 0

  return { result, check, checking, error, pausedSeconds }
}
