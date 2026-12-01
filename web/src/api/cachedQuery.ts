import { useQuery, type QueryKey } from '@tanstack/react-query'

/**
 * A query another hook loads, read from the cache: it never sends a request, and updates when that hook's
 * query lands. For a part of the page that only shows the data, such as the breadcrumb trail.
 *
 * It names no query function. Every observer writes its options onto the shared query, so a reader that
 * re-renders after the page would otherwise leave the query with no way to refetch (`skipToken` makes a later
 * invalidation fail with "Missing queryFn"). With none set, a fetch borrows the page observer's function.
 */
export function useCachedQuery<T>(queryKey: QueryKey) {
  return useQuery<T>({ queryKey, enabled: false })
}
