import { useMutation, useQueryClient } from '@tanstack/react-query'
import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { useApi } from '@/api/ApiContext'
import { unwrap } from '@/api/client'
import { ApiError } from '@/api/errors'
import type { components } from '@/api/schema'
import { sleep, useClock, useNow } from '@/lib/clock'
import { useWsKey } from '@/workspace/keys'

export type PublishRequest = components['schemas']['PublishRequest']
export type PublishJob = components['schemas']['PublishJobDto']
export type Validation = components['schemas']['ValidationDto']
export type ValidateRequest = components['schemas']['ValidatePostRequest']

/** Publishes a saved post. `If-Match` is the `ETag` of the post as the composer last saw it. */
export function usePublish(postId: string) {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: ({ etag, body }: { etag: string | null; body: PublishRequest }) =>
      unwrap(
        api.POST('/api/v1/posts/{id}/publish', {
          params: { path: { id: postId } },
          headers: { 'If-Match': etag ?? '' },
          body,
        }),
      ),
    onSuccess: () => {
      void qc.invalidateQueries({ queryKey: key('publishJobs') })
      void qc.invalidateQueries({ queryKey: key('posts') })
    },
  })
}

/** After the first answer, a change is checked again this long after the last one. */
const RECHECK_MS = 800

/**
 * The server's check of a post for one publish request: run when the dialog opens (`request` goes from null to a
 * request) and again 800 ms after the last change. The answer says which request it was for, so a button can be
 * enabled only by the answer to what the user sees now. A `429` keeps the last answer and holds checks back until
 * `Retry-After` has passed.
 */
export function usePublishCheck(postId: string, request: ValidateRequest | null, version: string | null) {
  const api = useApi()
  const clock = useClock()
  const [answer, setAnswer] = useState<{ key: string; result: Validation } | null>(null)
  const [error, setError] = useState<unknown>(null)
  const [pausedUntil, setPausedUntil] = useState<number | null>(null)
  const latest = useRef(0)
  const ranOnce = useRef(false)
  const paused = useRef<number | null>(null)
  // The post's ETag is part of what is checked: a reloaded post is a new thing to check.
  const key = useMemo(() => (request ? JSON.stringify([request, version]) : null), [request, version])
  const keyRef = useRef(key)
  useEffect(() => {
    keyRef.current = key
  }, [key])

  const run = useCallback(
    async (body: ValidateRequest, forKey: string) => {
      const mine = ++latest.current
      setError(null)
      try {
        const result = await unwrap(api.POST('/api/v1/posts/{id}/validate', { params: { path: { id: postId } }, body }))
        if (mine === latest.current) setAnswer({ key: forKey, result })
      } catch (e) {
        if (mine !== latest.current) return
        if (e instanceof ApiError && e.status === 429) {
          const until = clock.now() + (e.retryAfter ?? 1) * 1000
          paused.current = until
          setPausedUntil(until)
        } else {
          setError(e)
        }
      }
    },
    [api, clock, postId],
  )

  useEffect(() => {
    if (key === null || request === null) return
    const controller = new AbortController()
    const wait = ranOnce.current ? RECHECK_MS : 0
    const hold = paused.current === null ? 0 : paused.current - clock.now()
    const go = () => {
      ranOnce.current = true
      void run(request, key)
    }
    if (wait === 0 && hold <= 0) go()
    else sleep(clock, Math.max(wait, hold), controller.signal).then(go, () => undefined)
    return () => {
      controller.abort()
    }
    // `request` is the same value as `key`, which is what changes. A new pause runs this again, so the request the
    // `429` held back is checked once `Retry-After` has passed.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key, clock, run, pausedUntil])

  /**
   * Replaces the current answer with a fresh check the server returned (a `409 smaller_copies_not_confirmed`),
   * only when it is for the request and version the dialog still shows.
   */
  const accept = useCallback((result: Validation, forRequest: ValidateRequest | null, forVersion: string | null) => {
    if (forRequest === null) return
    const forKey = JSON.stringify([forRequest, forVersion])
    if (forKey !== keyRef.current) return
    // Bump so a check already in flight cannot land over the accepted answer.
    latest.current += 1
    setError(null)
    setAnswer({ key: forKey, result })
  }, [])

  const now = useNow(1000)
  const pausedSeconds = pausedUntil !== null && pausedUntil > now ? Math.ceil((pausedUntil - now) / 1000) : 0
  const current = answer !== null && answer.key === key
  return {
    /** The last answer, even when it is for an older request. */
    result: answer?.result ?? null,
    /** Whether that answer is for what the dialog shows now. */
    current,
    /** Waiting for the answer to the current request. */
    checking: key !== null && !current && error === null,
    error,
    pausedSeconds,
    accept,
  }
}
