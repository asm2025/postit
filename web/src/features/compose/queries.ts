import { keepPreviousData, skipToken, useMutation, useQueries, useQuery, useQueryClient } from '@tanstack/react-query'
import { useApi } from '@/api/ApiContext'
import { ensureOk, unwrap, unwrapWithEtag } from '@/api/client'
import type { components } from '@/api/schema'
import { useWsKey, wsKey } from '@/workspace/keys'
import { useWorkspace, type WorkspaceDto } from '@/workspace/context'
import type { PostDto } from './state'

export type PostSummary = components['schemas']['PostSummaryDto']
export type PostStatus = components['schemas']['PostStatusDto']

/** A post as the server last sent it, with the `ETag` header that goes back as `If-Match`. */
export interface TaggedPost {
  post: PostDto
  etag: string | null
}

/** The options an account's agent accepts on a post, as the agent's options schema. */
export function usePublishOptions(accountId: string) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('publishOptions', accountId),
    queryFn: () => unwrap(api.GET('/api/v1/accounts/{id}/publish-options', { params: { path: { id: accountId } } })),
    staleTime: 5 * 60_000,
  })
}

type WsKey = ReturnType<typeof useWsKey>
const postKey = (key: WsKey, id: string | null) => key('posts', id)

/** One post of the active workspace, keeping its `ETag`. */
export function usePost(id: string | null) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: postKey(key, id),
    enabled: id !== null,
    retry: false,
    // A post being edited is the user's working copy; it is re-read on demand, not behind their back.
    staleTime: Infinity,
    queryFn: async (): Promise<TaggedPost> => {
      const { data, etag } = await unwrapWithEtag(api.GET('/api/v1/posts/{id}', { params: { path: { id: id ?? '' } } }))
      return { post: data, etag }
    },
  })
}

/**
 * The post `usePost` loaded, read from the cache: it never sends a request. For a part of the page
 * that only shows the post, such as the breadcrumb trail, which re-renders when the page's own query lands.
 */
export function usePostCached(id: string | null) {
  const key = useWsKey()
  return useQuery<TaggedPost>({ queryKey: postKey(key, id), queryFn: skipToken, retry: false })
}

/**
 * Which other workspace of the user's holds the post `id`, once the active one has answered that it has none:
 * a link opened in a new tab starts in the user's own workspace, whichever one the post is in. Each workspace is
 * looked in by naming it on the request (`''` is the user's own), one read each, never retried.
 */
export function usePostElsewhere(
  id: string | null,
  enabled: boolean,
): { workspace: WorkspaceDto | undefined; searching: boolean } {
  const api = useApi()
  const { workspaces, actAs } = useWorkspace()
  const others = workspaces.filter((w) => (w.own ? null : w.owner.id) !== actAs)
  const looks = useQueries({
    queries: others.map((w) => {
      const owner = w.own ? '' : w.owner.id
      return {
        // Keyed like the workspace data it is, so a switch drops it with the rest.
        queryKey: wsKey(w.own ? null : w.owner.id, 'postElsewhere', id),
        enabled: enabled && id !== null,
        retry: false,
        staleTime: Infinity,
        queryFn: async () => {
          await unwrap(
            api.GET('/api/v1/posts/{id}', {
              params: { path: { id: id ?? '' } },
              headers: { 'X-Postit-Act-As': owner },
            }),
          )
          return true
        },
      }
    }),
  })
  const at = looks.findIndex((look) => look.isSuccess)
  return {
    workspace: at === -1 ? undefined : others[at],
    searching: enabled && at === -1 && looks.some((look) => look.isFetching || look.isPending),
  }
}

export interface PostFilters {
  status?: PostStatus
  campaign?: string
  page: number
  pageSize: number
}

/** The workspace's posts (never the replies to comments), newest first. */
export function usePosts({ status, campaign, page, pageSize }: PostFilters) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('posts', 'list', { status, campaign, page, pageSize }),
    queryFn: () =>
      unwrap(
        api.GET('/api/v1/posts', {
          params: { query: { status, campaign_id: campaign, kind: 'post', page, page_size: pageSize } },
        }),
      ),
    placeholderData: keepPreviousData,
  })
}

/** Deletes a post. Needs `If-Match`; the caller checks `publish` first when the post has live history. */
export function useDeletePost() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: ({ id, etag }: { id: string; etag: string | null }) =>
      ensureOk(
        api.DELETE('/api/v1/posts/{id}', {
          params: { path: { id } },
          headers: { 'If-Match': etag ?? '' },
        }),
      ),
    onSuccess: (_data, { id }) => {
      qc.removeQueries({ queryKey: key('posts', id) })
      return qc.invalidateQueries({ queryKey: key('posts', 'list') })
    },
  })
}
