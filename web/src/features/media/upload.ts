import type { ApiClient } from '@/api/client'
import { ApiError } from '@/api/errors'
import type { components } from '@/api/schema'
import { sleep, systemClock, type Clock } from '@/lib/clock'
import { dropUpload, findUpload, saveUpload } from './uploadStore'

export type Media = components['schemas']['MediaDto']

/** Eight failures in a row: the session is kept, so the user can resume it later. */
export class UploadStalled extends Error {
  constructor() {
    super('upload_stalled')
    this.name = 'UploadStalled'
  }
}

const MAX_FAILURES = 8
const MAX_DELAY_MS = 30_000

export interface UploadOptions {
  api: ApiClient
  /** The workspace the upload belongs to, as `getActAs()` held when it was added. */
  owner: string | null
  signal?: AbortSignal
  onProgress: (sent: number, total: number) => void
  clock?: Clock
}

interface Result {
  data?: unknown
  error?: unknown
  response: Response
}

function failure({ response, error }: Result): ApiError {
  const retry = Number(response.headers.get('Retry-After'))
  return ApiError.from(response.status, error, Number.isFinite(retry) && retry > 0 ? retry : undefined)
}

/** A refusal worth trying again: a timeout, a rate limit, or a server fault. */
function isRetryable(e: unknown): boolean {
  if (e instanceof ApiError) return e.status === 408 || e.status === 429 || e.status >= 500
  return true // fetch rejected: the network dropped
}

/** A refusal that ends the session for good. */
function endsSession(e: unknown): boolean {
  return e instanceof ApiError && (e.status === 404 || e.status === 413 || e.status === 415)
}

const isMismatch = (e: unknown) => e instanceof ApiError && e.code === 'upload_offset_mismatch'

/**
 * Uploads `file` in chunks and returns the finished asset. A session started for this very file
 * (name, size, last-modified) is resumed from the offset the server reports; a lost connection
 * waits and re-reads that offset before sending again.
 */
export async function uploadFile(file: File, opts: UploadOptions): Promise<Media> {
  const { api, owner, signal, onProgress } = opts
  const clock = opts.clock ?? systemClock
  const idempotencyKey = crypto.randomUUID()
  const size = file.size
  let failures = 0

  // Counts a failure and waits it out: a Retry-After wins, else exponential back-off with full jitter.
  const nap = async (e: unknown) => {
    failures += 1
    if (failures >= MAX_FAILURES) throw new UploadStalled()
    const retryAfter = e instanceof ApiError ? e.retryAfter : undefined
    const delay =
      retryAfter !== undefined ? retryAfter * 1000 : Math.random() * Math.min(MAX_DELAY_MS, 1000 * 2 ** (failures - 1))
    await sleep(clock, delay, signal)
  }
  const retrying = async <T>(op: () => Promise<T>): Promise<T> => {
    for (;;) {
      try {
        return await op()
      } catch (e) {
        if (signal?.aborted || !isRetryable(e)) throw e
        await nap(e)
      }
    }
  }

  const head = async (id: string): Promise<number> => {
    const res = await api.HEAD('/api/v1/media/uploads/{id}', { params: { path: { id } }, signal })
    if (!res.response.ok) throw failure(res)
    const offset = Number(res.response.headers.get('Upload-Offset'))
    if (!Number.isFinite(offset)) throw new ApiError(res.response.status, 'unknown')
    return offset
  }

  let session: { id: string; chunkMax: number; offset: number } | null = null
  const stored = findUpload(owner, file)
  if (stored) {
    try {
      const offset = await retrying(() => head(stored.sessionId))
      session = { id: stored.sessionId, chunkMax: stored.chunkMax, offset }
    } catch (e) {
      if (!(e instanceof ApiError && e.status === 404)) throw e
      dropUpload(stored.sessionId) // expired on the server: start over
    }
  }
  if (!session) {
    const started = await retrying(async () => {
      const res = await api.POST('/api/v1/media/uploads', {
        body: { filename: file.name, size },
        headers: { 'Idempotency-Key': idempotencyKey },
        signal,
      })
      if (res.data === undefined) throw failure(res)
      return res.data
    })
    session = { id: started.id, chunkMax: started.chunk_max, offset: started.offset }
    saveUpload({
      sessionId: started.id,
      owner,
      name: file.name,
      size,
      lastModified: file.lastModified,
      chunkMax: started.chunk_max,
      expiresAt: started.expires_at ? Date.parse(started.expires_at) : null,
    })
  }
  const { id, chunkMax } = session
  let offset = session.offset
  onProgress(offset, size)

  const put = async (start: number): Promise<number> => {
    const chunk = file.slice(start, Math.min(size, start + chunkMax))
    const res = await api.PUT('/api/v1/media/uploads/{id}', {
      params: {
        path: { id },
        header: { 'Content-Range': `bytes ${String(start)}-${String(start + chunk.size - 1)}/${String(size)}` },
      },
      // The raw bytes: `openapi-fetch` would JSON-encode a body otherwise.
      body: chunk as unknown as string,
      bodySerializer: (b: unknown) => b as BodyInit,
      headers: { 'Content-Type': 'application/octet-stream' },
      signal,
    })
    if (res.data === undefined) throw failure(res)
    return res.data.offset
  }
  const complete = async (): Promise<Media> => {
    const res = await api.POST('/api/v1/media/uploads/{id}/complete', { params: { path: { id } }, signal })
    if (res.data === undefined) throw failure(res)
    return res.data
  }
  const readMedia = async (): Promise<Media> => {
    const res = await api.GET('/api/v1/media/{id}', { params: { path: { id } }, signal })
    if (res.data === undefined) throw failure(res)
    return res.data
  }

  let needHead = false
  let mismatches = 0
  for (;;) {
    while (offset < size) {
      signal?.throwIfAborted()
      try {
        if (needHead) {
          offset = await head(id)
          needHead = false
          onProgress(offset, size)
          if (offset >= size) break
        }
        offset = await put(offset)
        failures = 0
        mismatches = 0
        onProgress(offset, size)
      } catch (e) {
        if (signal?.aborted) throw e
        if (isMismatch(e)) {
          mismatches += 1
          if (mismatches > 1) throw e
          needHead = true
          continue
        }
        if (!isRetryable(e)) {
          if (endsSession(e)) dropUpload(id)
          throw e
        }
        needHead = true
        await nap(e)
      }
    }

    try {
      const media = await complete()
      dropUpload(id)
      return media
    } catch (e) {
      if (signal?.aborted) throw e
      if (isMismatch(e)) {
        mismatches += 1
        if (mismatches > 1) throw e
        offset = await retrying(() => head(id))
        continue
      }
      if (!isRetryable(e)) {
        if (endsSession(e)) dropUpload(id)
        throw e
      }
      // The check runs to its end even when this request is lost: read the asset to see how it went.
      try {
        const media = await readMedia()
        if (media.status === 'processing' || media.status === 'ready') {
          dropUpload(id)
          return media
        }
      } catch (readError) {
        if (signal?.aborted) throw readError
      }
      await nap(e)
    }
  }
}
