import { retryRateLimited } from '@/api/queryClient'
import { keepPreviousData, useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useApi } from '@/api/ApiContext'
import { useCachedQuery } from '@/api/cachedQuery'
import { ensureOk, unwrap } from '@/api/client'
import type { components } from '@/api/schema'
import { useWsKey } from '@/workspace/keys'

export type Account = components['schemas']['AccountDto']

export interface AccountFilters {
  platform?: string
  includeDisconnected?: boolean
  page: number
  pageSize: number
}

/** The accounts of the active workspace the caller reaches, newest first. */
export function useAccounts(filters: AccountFilters) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('accounts', 'list', filters),
    queryFn: () =>
      unwrap(
        api.GET('/api/v1/accounts', {
          params: {
            query: {
              platform: filters.platform,
              include_disconnected: filters.includeDisconnected,
              page: filters.page,
              page_size: filters.pageSize,
            },
          },
        }),
      ),
    placeholderData: keepPreviousData,
  })
}

/** Every account of the workspace the caller reaches, whatever the page size: pages are read until the total is met. */
export function useAllAccounts({ includeDisconnected = false }: { includeDisconnected?: boolean } = {}) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('accounts', 'all', { includeDisconnected }),
    queryFn: async () => {
      const pageSize = 100 // the server's largest
      const out: Account[] = []
      for (let page = 1; ; page += 1) {
        const res = await unwrap(
          api.GET('/api/v1/accounts', {
            params: { query: { include_disconnected: includeDisconnected, page, page_size: pageSize } },
          }),
        )
        out.push(...res.data)
        if (page * pageSize >= res.total || res.data.length === 0) return out
      }
    },
  })
}

type WsKey = ReturnType<typeof useWsKey>
const accountKey = (key: WsKey, id: string) => key('accounts', 'one', id)

/** One account of the active workspace. A `404` is an account that is not there or outside the grant's limit. */
export function useAccount(id: string) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: accountKey(key, id),
    queryFn: () => unwrap(api.GET('/api/v1/accounts/{id}', { params: { path: { id } } })),
    retry: retryRateLimited,
  })
}

/** The account `useAccount` loaded, read from the cache: it never sends a request. */
export function useAccountCached(id: string) {
  const key = useWsKey()
  return useCachedQuery<Account>(accountKey(key, id))
}

/** The owner's actions on an account. The routes are owner-only: a delegate never gets to call them. */
export function useAccountActions(id: string) {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  const refresh = () => qc.invalidateQueries({ queryKey: key('accounts') })
  const patch = (body: { display_name?: string; test_account?: boolean }) =>
    unwrap(api.PATCH('/api/v1/accounts/{id}', { params: { path: { id } }, body }))
  return {
    rename: useMutation({ mutationFn: (display_name: string) => patch({ display_name }), onSuccess: refresh }),
    setTestAccount: useMutation({ mutationFn: (test_account: boolean) => patch({ test_account }), onSuccess: refresh }),
    check: useMutation({
      mutationFn: () => unwrap(api.POST('/api/v1/accounts/{id}/check', { params: { path: { id } } })),
      onSuccess: refresh,
    }),
    disconnect: useMutation({
      mutationFn: () => unwrap(api.DELETE('/api/v1/accounts/{id}', { params: { path: { id } } })),
      onSuccess: refresh,
    }),
  }
}

export type WritingStyle = components['schemas']['WritingStyleDto']
export type WritingStyleInput = components['schemas']['PutWritingStyleRequest']

export function useWritingStyle(id: string) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('accounts', 'style', id),
    queryFn: () => unwrap(api.GET('/api/v1/accounts/{id}/writing-style', { params: { path: { id } } })),
  })
}

export function useSaveWritingStyle(id: string) {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: (body: WritingStyleInput) =>
      unwrap(api.PUT('/api/v1/accounts/{id}/writing-style', { params: { path: { id } }, body })),
    onSuccess: (saved) => {
      qc.setQueryData(key('accounts', 'style', id), saved)
    },
  })
}

export type PendingConnection = components['schemas']['PendingSummaryDto']

/** Connections the owner started and did not finish. Owner only: pass `enabled` false elsewhere. */
export function usePendingConnections(enabled: boolean) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('accounts', 'pending'),
    queryFn: () => unwrap(api.GET('/api/v1/accounts/pending-connections')),
    enabled,
  })
}

export function useCancelPending() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: (pendingId: string) =>
      ensureOk(api.DELETE('/api/v1/accounts/pending-connections/{id}', { params: { path: { id: pendingId } } })),
    onSuccess: () => qc.invalidateQueries({ queryKey: key('accounts', 'pending') }),
  })
}

export type TargetGroup = components['schemas']['TargetGroupDto']
export type TargetGroupInput = components['schemas']['TargetGroupRequest']

/** The workspace's target groups: named sets of accounts, as far as the caller reaches them. */
export function useTargetGroups(page: number, pageSize: number) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('targetGroups', 'list', page, pageSize),
    queryFn: () => unwrap(api.GET('/api/v1/target-groups', { params: { query: { page, page_size: pageSize } } })),
    placeholderData: keepPreviousData,
  })
}

/** Creates a group, or replaces the one named by `id`. A replace keeps the members the caller cannot see. */
export function useSaveTargetGroup() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: ({ id, body }: { id?: string; body: TargetGroupInput }) =>
      id === undefined
        ? unwrap(api.POST('/api/v1/target-groups', { body }))
        : unwrap(api.PUT('/api/v1/target-groups/{id}', { params: { path: { id } }, body })),
    onSuccess: () => qc.invalidateQueries({ queryKey: key('targetGroups') }),
  })
}

export function useDeleteTargetGroup() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: (id: string) => ensureOk(api.DELETE('/api/v1/target-groups/{id}', { params: { path: { id } } })),
    onSuccess: () => qc.invalidateQueries({ queryKey: key('targetGroups') }),
  })
}
