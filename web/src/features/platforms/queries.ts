import { useQuery } from '@tanstack/react-query'
import { useApi } from '@/api/ApiContext'
import { useCachedQuery } from '@/api/cachedQuery'
import { unwrap } from '@/api/client'
import type { components } from '@/api/schema'

export type Platform = components['schemas']['AgentDescriptor']

const FIVE_MINUTES = 5 * 60_000
const PLATFORMS_KEY = ['platforms'] as const

/**
 * The platforms accounts can be connected to here, in the order to show them. The list is the
 * same in every workspace, so it is not keyed by one and the request goes out without act-as.
 */
export function usePlatforms() {
  const api = useApi()
  return useQuery({
    queryKey: PLATFORMS_KEY,
    queryFn: () => unwrap(api.GET('/api/v1/platforms')),
    staleTime: FIVE_MINUTES,
  })
}

/** The platform list `usePlatforms` loaded, read from the cache: it never sends a request. */
export function usePlatformsCached() {
  return useCachedQuery<Platform[]>(PLATFORMS_KEY)
}

/** One platform of that list, or undefined while it loads or when the deployment does not offer it. */
export function usePlatform(id: string | undefined): Platform | undefined {
  const platforms = usePlatforms()
  return id === undefined ? undefined : platforms.data?.find((p) => p.platform === id)
}

function toDataUrl(blob: Blob): Promise<string> {
  return new Promise((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => {
      resolve(reader.result as string)
    }
    reader.onerror = () => {
      reject(reader.error ?? new Error('The icon could not be read.'))
    }
    reader.readAsDataURL(blob)
  })
}

/**
 * A `data:` URL for the platform's icon. The icon route needs the bearer token, so an `<img>`
 * cannot load it by address; the PNG is fetched through the API client and kept for good. It is
 * not an object URL: the content security policy's `img-src` allows `data:` but not `blob:`.
 */
export function usePlatformIcon(id: string | undefined): string | undefined {
  const api = useApi()
  const query = useQuery({
    queryKey: ['platformIcon', id],
    enabled: id !== undefined,
    staleTime: Infinity,
    queryFn: async () => {
      const blob = await unwrap(
        api.GET('/api/v1/platforms/{id}/icon', { params: { path: { id: id ?? '' } }, parseAs: 'blob' }),
      )
      return toDataUrl(blob)
    },
  })
  return query.data
}
