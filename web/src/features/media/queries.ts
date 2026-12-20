import { retryRateLimited } from '@/api/queryClient'
import { keepPreviousData, useMutation, useQueries, useQuery, useQueryClient } from '@tanstack/react-query'
import { useApi } from '@/api/ApiContext'
import { ensureOk, unwrap } from '@/api/client'
import type { components } from '@/api/schema'
import { useWsKey } from '@/workspace/keys'

export type Media = components['schemas']['MediaDto']
export type ViewUrls = components['schemas']['ViewUrlsDto']

/** The workspace's media, newest first. */
export function useMediaList(page: number, pageSize: number) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('media', page, pageSize),
    queryFn: () => unwrap(api.GET('/api/v1/media', { params: { query: { page, page_size: pageSize } } })),
    placeholderData: keepPreviousData,
  })
}

/** One file of the workspace (for a post's attachment list, which holds IDs only). */
export function useMediaItem(id: string) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('media', 'one', id),
    queryFn: () => unwrap(api.GET('/api/v1/media/{id}', { params: { path: { id } } })),
    retry: retryRateLimited,
  })
}

/** The files of a post, as far as they have loaded (same cache entries as `useMediaItem`). */
export function useMediaItems(ids: readonly string[]): Media[] {
  const api = useApi()
  const key = useWsKey()
  const results = useQueries({
    queries: ids.map((id) => ({
      queryKey: key('media', 'one', id),
      queryFn: () => unwrap(api.GET('/api/v1/media/{id}', { params: { path: { id } } })),
      retry: retryRateLimited,
    })),
  })
  return results.flatMap((r) => (r.data ? [r.data] : []))
}

/** Storage used against the quota. */
export function useMediaUsage() {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('media', 'usage'),
    queryFn: () => unwrap(api.GET('/api/v1/media/usage')),
  })
}

/** Signed URLs for the file and its thumbnail; they live ten minutes, so they are re-read after eight. */
export function useViewUrls(id: string, enabled = true) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('media', 'urls', id),
    queryFn: () => unwrap(api.GET('/api/v1/media/{id}/view-url', { params: { path: { id } } })),
    staleTime: 8 * 60_000,
    enabled,
  })
}

export function useDeleteMedia() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: (id: string) => ensureOk(api.DELETE('/api/v1/media/{id}', { params: { path: { id } } })),
    onSuccess: () => qc.invalidateQueries({ queryKey: key('media') }),
  })
}
