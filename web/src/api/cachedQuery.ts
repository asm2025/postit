import { notifyManager, useQueryClient, type QueryKey } from '@tanstack/react-query'
import { useCallback, useSyncExternalStore } from 'react'

/** What a cache reader knows of the query: its data once loaded, and whether loading it failed. */
export interface CachedQuery<T> {
  data: T | undefined
  isError: boolean
}

/**
 * A query another hook loads, read from the cache: it never sends a request, and updates when that hook's
 * query lands. For a part of the page that only shows the data, such as the breadcrumb trail.
 *
 * It watches the cache and is not an observer of the query. Every observer writes its options onto the shared query,
 * so one with no query function to give could leave the query with no way to refetch, and TanStack Query logs an
 * error for it on every render in development.
 */
export function useCachedQuery<T>(queryKey: QueryKey): CachedQuery<T> {
  const client = useQueryClient()
  const subscribe = useCallback(
    (onChange: () => void) => client.getQueryCache().subscribe(notifyManager.batchCalls(onChange)),
    [client],
  )
  const state = useSyncExternalStore(subscribe, () => client.getQueryState<T>(queryKey))
  return { data: state?.data, isError: state?.status === 'error' }
}
