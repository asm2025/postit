import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useApi } from '@/api/ApiContext'
import { unwrap } from '@/api/client'
import type { components } from '@/api/schema'
import { useWsKey } from '@/workspace/keys'

export type BrandProfile = components['schemas']['BrandProfileDto']
export type BrandProfileInput = components['schemas']['PutBrandProfileRequest']

/** The workspace's brand profile; an owner who never wrote one gets an empty profile back. */
export function useBrandProfile() {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('brand'),
    queryFn: () => unwrap(api.GET('/api/v1/brand-profile')),
  })
}

/** Replaces the profile; every field is sent, so a cleared field is cleared. */
export function useSaveBrandProfile() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: (
      body: Required<Omit<BrandProfileInput, 'default_language'>> & Pick<BrandProfileInput, 'default_language'>,
    ) => unwrap(api.PUT('/api/v1/brand-profile', { body })),
    onSuccess: (profile) => {
      qc.setQueryData(key('brand'), profile)
    },
  })
}
