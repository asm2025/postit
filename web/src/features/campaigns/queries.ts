import { keepPreviousData, useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useApi } from '@/api/ApiContext'
import { ensureOk, unwrap } from '@/api/client'
import type { components } from '@/api/schema'
import { useWsKey } from '@/workspace/keys'

export type Campaign = components['schemas']['CampaignDto']
export type CampaignInput = components['schemas']['CreateCampaignRequest']
export type CampaignPatch = components['schemas']['PatchCampaignRequest']

export interface CampaignFilters {
  includeArchived: boolean
  page: number
  pageSize: number
}

/** The workspace's campaigns, newest first; archived ones only when asked for. */
export function useCampaigns({ includeArchived, page, pageSize }: CampaignFilters) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('campaigns', includeArchived, page, pageSize),
    queryFn: () =>
      unwrap(
        api.GET('/api/v1/campaigns', {
          params: { query: { include_archived: includeArchived, page, page_size: pageSize } },
        }),
      ),
    placeholderData: keepPreviousData,
  })
}

/** Creates a campaign, or patches one with only the fields that changed (`null` clears a date or a color). */
export function useSaveCampaign() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: ({ id, body }: { id?: string; body: CampaignInput | CampaignPatch }) =>
      id === undefined
        ? unwrap(api.POST('/api/v1/campaigns', { body: body as CampaignInput }))
        : unwrap(api.PATCH('/api/v1/campaigns/{id}', { params: { path: { id } }, body })),
    onSuccess: () => qc.invalidateQueries({ queryKey: key('campaigns') }),
  })
}

export function useDeleteCampaign() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: (id: string) => ensureOk(api.DELETE('/api/v1/campaigns/{id}', { params: { path: { id } } })),
    onSuccess: () => qc.invalidateQueries({ queryKey: key('campaigns') }),
  })
}
