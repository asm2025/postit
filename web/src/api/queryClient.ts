import { MutationCache, QueryCache, QueryClient } from '@tanstack/react-query'
import { getActAs, notifyDelegationInvalid, subscribeActAs } from '@/workspace/store'
import { ApiError } from './errors'

/** Codes that mean the caller's own status or role changed: re-check `/me` so the gate moves them. */
const RECHECK_ME = new Set(['account_pending', 'account_disabled', 'forbidden'])

/**
 * The `retry` of a query that must not try again on failure: it still waits out a rate limit (the client's
 * `retryDelay` reads `Retry-After`) and tries again, twice at most, since a 429 says nothing about the data.
 */
export const retryRateLimited = (count: number, error: unknown) =>
  count < 2 && error instanceof ApiError && error.status === 429

/**
 * The app's query client (tests pass `retry: false`). `/me`'s own errors are left to the
 * gate; re-fetching `/me` from its own failure would loop. A `delegation_invalid` answer while a
 * workspace is active means that grant ended: `onDelegationInvalid` runs once per stored owner
 * (the workspace provider answers it by returning to the user's own workspace).
 */
export function createQueryClient({
  retry = true,
  onDelegationInvalid = notifyDelegationInvalid,
}: { retry?: boolean; onDelegationInvalid?: () => void } = {}): QueryClient {
  let handled: string | null = null
  subscribeActAs(() => {
    handled = null
  })
  const recheck = (error: unknown, key: unknown) => {
    if (!(error instanceof ApiError)) return
    if (error.code === 'delegation_invalid') {
      const owner = getActAs()
      if (owner !== null && owner !== handled) {
        handled = owner
        onDelegationInvalid()
      }
      return
    }
    if (key !== 'me' && RECHECK_ME.has(error.code)) {
      void client.invalidateQueries({ queryKey: ['me'] })
    }
  }
  const client: QueryClient = new QueryClient({
    queryCache: new QueryCache({
      onError: (error, query) => {
        recheck(error, query.queryKey[0])
      },
    }),
    mutationCache: new MutationCache({
      onError: (error) => {
        recheck(error, undefined)
      },
    }),
    defaultOptions: {
      queries: {
        // A server error is tried twice more; a rate-limited read waits as long as the server asks and
        // tries again; any other client error is final.
        retry: retry
          ? (count, error) => count < 2 && (!(error instanceof ApiError) || error.status >= 500 || error.status === 429)
          : false,
        retryDelay: (count, error) =>
          error instanceof ApiError && error.status === 429 && error.retryAfter !== undefined
            ? error.retryAfter * 1000
            : Math.min(1000 * 2 ** count, 30_000),
        refetchOnWindowFocus: false,
      },
      mutations: { retry: false },
    },
  })
  return client
}
