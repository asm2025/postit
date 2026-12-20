import { retryRateLimited } from '@/api/queryClient'
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import i18next from 'i18next'
import { useApi } from '@/api/ApiContext'
import { useCachedQuery } from '@/api/cachedQuery'
import { ensureOk, unwrap } from '@/api/client'
import { ApiError } from '@/api/errors'
import type { components } from '@/api/schema'
import { useWsKey } from '@/workspace/keys'

type Schemas = components['schemas']

export type AiPreset = Schemas['AiPresetDto']
export type AiProvider = Schemas['AiProviderDto']
export type AiOwnerProvider = Schemas['AiOwnerProviderDto']
export type AiDelegateProvider = Schemas['AiDelegateProviderDto']
export type AiModel = Schemas['AiModelDto']
export type AiModelList = Schemas['AiModelListDto']
export type AiTestResult = Schemas['AiTestResultDto']
export type AiGeneration = Schemas['AiGenerationDto']
export type Generation = Schemas['GenerationDto']
export type GenerateInput = Schemas['GenerateRequestDto']
export type CreateProviderInput = Schemas['CreateAiProviderDto']
export type UpdateProviderInput = Schemas['UpdateAiProviderDto']

const ONE_HOUR = 60 * 60_000
const TEN_MINUTES = 10 * 60_000

/**
 * The preset catalog. The same in every workspace, so it is keyed outside them and sent
 * without act-as; a server built without AI answers it with 404.
 */
export function useAiPresets() {
  const api = useApi()
  return useQuery({
    queryKey: ['aiPresets'],
    queryFn: () => unwrap(api.GET('/api/v1/ai/presets')),
    staleTime: ONE_HOUR,
  })
}

/**
 * Whether this server has AI at all: `false` on the 404 a server built without its `ai` feature
 * answers every `/ai` route with, `true` once the catalog loads, `undefined` while it loads or
 * after any other error. Every piece of AI UI waits for `true`.
 */
export function useAiAvailable(): boolean | undefined {
  const presets = useAiPresets()
  if (presets.data) return true
  if (presets.error instanceof ApiError && presets.error.status === 404) return false
  return undefined
}

/** The name to show for a provider: its preset's, or "Custom provider" for a pasted entry. */
export function presetName(provider: { preset: string }, presets: AiPreset[] | undefined): string {
  return presets?.find((p) => p.key === provider.preset)?.name ?? i18next.t('customPreset', { ns: 'ai' })
}

/** The providers the caller may see: the owner's view for the owner, names and models for a delegate. */
export function useAiProviders(enabled = true) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('ai', 'providers'),
    enabled,
    queryFn: () => unwrap(api.GET('/api/v1/ai/providers')),
  })
}

type WsKey = ReturnType<typeof useWsKey>
const providerKey = (key: WsKey, id: string | undefined) => key('ai', 'provider', id)

export function useAiProvider(id: string | undefined) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: providerKey(key, id),
    enabled: id !== undefined,
    queryFn: () => unwrap(api.GET('/api/v1/ai/providers/{id}', { params: { path: { id: id ?? '' } } })),
  })
}

/** The provider `useAiProvider` loaded, read from the cache: it never sends a request. */
export function useAiProviderCached(id: string) {
  const key = useWsKey()
  return useCachedQuery<AiProvider>(providerKey(key, id))
}

/**
 * A provider's models: the configured ones and the provider's live list. Each load charges the
 * per-user AI bucket, so nothing refetches by itself: a long stale time, no refetch on focus,
 * reconnect, or mount, and no retry.
 */
export function useAiModels(id: string | undefined, { enabled }: { enabled: boolean }) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('ai', 'models', id),
    enabled: enabled && id !== undefined,
    staleTime: TEN_MINUTES,
    refetchOnWindowFocus: false,
    refetchOnReconnect: false,
    refetchOnMount: false,
    retry: retryRateLimited,
    queryFn: () => unwrap(api.GET('/api/v1/ai/providers/{id}/models', { params: { path: { id: id ?? '' } } })),
  })
}

/**
 * Adds a provider. The mutation's variables hold the API key, so the mutation is dropped as soon
 * as nothing watches it (`gcTime: 0`); the form clears its own copy on success.
 */
export function useCreateProvider() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    gcTime: 0,
    mutationFn: (body: CreateProviderInput) => unwrap(api.POST('/api/v1/ai/providers', { body })),
    onSuccess: async (provider) => {
      qc.setQueryData(key('ai', 'provider', provider.id), provider)
      await qc.invalidateQueries({ queryKey: key('ai', 'providers') })
    },
  })
}

/** Changes a provider; like `useCreateProvider`, the variables may hold a key and are not kept. */
export function useUpdateProvider(id: string) {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    gcTime: 0,
    mutationFn: (body: UpdateProviderInput) =>
      unwrap(api.PATCH('/api/v1/ai/providers/{id}', { params: { path: { id } }, body })),
    onSuccess: async (provider) => {
      qc.setQueryData(key('ai', 'provider', id), provider)
      await qc.invalidateQueries({ queryKey: key('ai', 'providers') })
      // The configured models may have changed; the live list is not refetched here.
      qc.removeQueries({ queryKey: key('ai', 'models', id) })
    },
  })
}

export function useDeleteProvider() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: (id: string) => ensureOk(api.DELETE('/api/v1/ai/providers/{id}', { params: { path: { id } } })),
    onSuccess: async (_none, id) => {
      qc.removeQueries({ queryKey: key('ai', 'provider', id) })
      qc.removeQueries({ queryKey: key('ai', 'models', id) })
      await qc.invalidateQueries({ queryKey: key('ai', 'providers') })
    },
  })
}

/** Tests the connection. Charges the AI bucket, so it runs on a click or once after create, never by itself. */
export function useTestProvider() {
  const api = useApi()
  return useMutation({
    mutationFn: (id: string) => unwrap(api.POST('/api/v1/ai/providers/{id}/test', { params: { path: { id } } })),
  })
}

export function useGenerations(page: number, pageSize: number) {
  const api = useApi()
  const key = useWsKey()
  return useQuery({
    queryKey: key('ai', 'generations', page, pageSize),
    queryFn: () => unwrap(api.GET('/api/v1/ai/generations', { params: { query: { page, page_size: pageSize } } })),
    placeholderData: (previous) => previous,
  })
}

/** Writes variants for the targets. Nothing is saved; the caller applies the draft to the composer. */
export function useGenerate() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  return useMutation({
    mutationFn: (body: GenerateInput) => unwrap(api.POST('/api/v1/ai/generate', { body })),
    onSettled: async () => {
      // Every attempt that reached the provider is a history row, failed ones included.
      await qc.invalidateQueries({ queryKey: key('ai', 'generations') })
    },
  })
}
