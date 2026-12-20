import { retryRateLimited } from '@/api/queryClient'
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { useEffect, useRef } from 'react'
import { useApi } from '@/api/ApiContext'
import { unwrap } from '@/api/client'
import { ApiError } from '@/api/errors'
import type { components } from '@/api/schema'
import { sleep, useClock } from '@/lib/clock'
import { useWsKey } from '@/workspace/keys'
import type { ContactImport } from '../queries'
import type { ImportOptions } from './columnMap'

type ImportForm = components['schemas']['ContactImportForm']

const POLL_MS = 2000
/** How long a start waits when the server says the first upload with this key is still running. */
const IN_PROGRESS_RETRY_MS = 2000

/**
 * One contact import. While it is `processing` it is read again every two seconds on the clock seam (so a test moves
 * time by hand), and not at all once it has finished.
 */
export function useContactImport(id: string | null) {
  const api = useApi()
  const key = useWsKey()
  const clock = useClock()
  const query = useQuery({
    queryKey: key('contacts', 'import', id),
    queryFn: () => unwrap(api.GET('/api/v1/contacts/imports/{id}', { params: { path: { id: id ?? '' } } })),
    enabled: id !== null,
    retry: retryRateLimited,
  })
  const processing = query.data?.status === 'processing'
  const { refetch } = query
  useEffect(() => {
    if (!processing) return undefined
    return clock.subscribe(() => {
      void refetch()
    }, POLL_MS)
  }, [clock, processing, refetch])
  return query
}

/**
 * Sends the file and its options as one multipart body. The key makes a retry or a second click answer the first
 * import; the browser sets `Content-Length` for a form body, which the server needs to honor the key. A `409
 * idempotency_in_progress` means the first upload with this key has not finished: wait two seconds and ask once more,
 * unless the page has gone away meanwhile.
 */
export function useStartContactImport() {
  const api = useApi()
  const qc = useQueryClient()
  const key = useWsKey()
  const clock = useClock()
  // Aborted when the page goes away, so a start waiting to retry does not send the file after it.
  const mounted = useRef<AbortController | null>(null)
  useEffect(() => {
    const controller = new AbortController()
    mounted.current = controller
    return () => {
      controller.abort()
    }
  }, [])
  return useMutation({
    mutationFn: async ({
      file,
      options,
      idempotencyKey,
    }: {
      file: File
      options: ImportOptions
      idempotencyKey: string
    }) => {
      const attempt = () => {
        const form = new FormData()
        // The options part comes first, as the server reads the parts in order.
        form.append('options', JSON.stringify(options))
        form.append('file', file, file.name)
        return unwrap(
          api.POST('/api/v1/contacts/import', {
            body: form as unknown as ImportForm,
            bodySerializer: () => form,
            headers: { 'Idempotency-Key': idempotencyKey },
          }),
        )
      }
      try {
        return await attempt()
      } catch (e) {
        if (!(e instanceof ApiError && e.code === 'idempotency_in_progress')) throw e
        await sleep(clock, IN_PROGRESS_RETRY_MS, mounted.current?.signal)
        return attempt()
      }
    },
    onSuccess: (started: ContactImport) => {
      qc.setQueryData(key('contacts', 'import', started.id), started)
    },
  })
}
