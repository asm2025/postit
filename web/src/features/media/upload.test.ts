import { createApiClient } from '@/api/client'
import { ApiError } from '@/api/errors'
import { API } from '@/test/fixtures'
import { createTestClock, type TestClock } from '@/test/clock'
import { mockUploadServer } from '@/test/uploadServer'
import { uploadFile, UploadStalled } from './upload'
import { findUpload, saveUpload, UPLOADS_KEY } from './uploadStore'

const api = createApiClient(API, {
  getAccessToken: () => 'test-token',
  renew: () => Promise.resolve(null),
  signOut: () => undefined,
})

function makeFile(size: number, name = 'a.png', lastModified = 1_000): File {
  const bytes = new Uint8Array(size)
  for (let i = 0; i < size; i++) bytes[i] = i % 251
  return new File([bytes], name, { lastModified, type: 'image/png' })
}

/** Lets the clock run until `promise` settles: every wait the upload sets is cut short. */
async function drive<T>(clock: TestClock, promise: Promise<T>): Promise<T> {
  let settled = false as boolean
  const outcome = promise.then(
    (value) => ({ ok: true as const, value }),
    (error: unknown) => ({ ok: false as const, error }),
  )
  void outcome.then(() => {
    settled = true
  })
  while (!settled) {
    await new Promise((resolve) => setTimeout(resolve, 0))
    if (clock.pending() > 0) clock.advance(60_000)
  }
  const result = await outcome
  if (!result.ok) throw result.error
  return result.value
}

const progress = () => {
  const seen: [number, number][] = []
  return {
    seen,
    onProgress: (sent: number, total: number) => {
      seen.push([sent, total])
    },
  }
}

let clock: TestClock
beforeEach(() => {
  sessionStorage.clear()
  clock = createTestClock(Date.parse('2030-01-01T00:00:00Z'))
})

describe('uploadFile', () => {
  it('uploads in chunks of chunk_max and completes', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    const { seen, onProgress } = progress()

    const media = await uploadFile(makeFile(10), { api, owner: null, onProgress, clock })

    expect(media.status).toBe('ready')
    expect(s.calls.put.map((p) => p.range)).toEqual(['bytes 0-3/10', 'bytes 4-7/10', 'bytes 8-9/10'])
    expect(seen.at(-1)).toEqual([10, 10])
    expect(s.calls.complete).toEqual(['up-1'])
    expect(findUpload(null, makeFile(10))).toBeNull()
  })

  it('a dropped chunk resumes from the HEAD offset', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    // The second chunk is stored but its answer is lost: sending it again would be a mismatch.
    s.faults.put.push('ok', 'stored-then-network')

    await drive(clock, uploadFile(makeFile(10), { api, owner: null, onProgress: () => undefined, clock }))

    expect(s.calls.head).toEqual(['up-1'])
    expect(s.calls.put.map((p) => p.range)).toEqual(['bytes 0-3/10', 'bytes 4-7/10', 'bytes 8-9/10'])
  })

  it('an offset mismatch re-reads and continues', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.faults.put.push(409)

    await uploadFile(makeFile(10), { api, owner: null, onProgress: () => undefined, clock })

    expect(s.calls.head).toEqual(['up-1'])
    expect(s.calls.put.map((p) => p.range)).toEqual(['bytes 0-3/10', 'bytes 0-3/10', 'bytes 4-7/10', 'bytes 8-9/10'])
  })

  it('two mismatches in a row stop', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.faults.put.push(409, 409)

    const error = await uploadFile(makeFile(10), { api, owner: null, onProgress: () => undefined, clock }).catch(
      (e: unknown) => e,
    )

    expect(error).toBeInstanceOf(ApiError)
    expect((error as ApiError).code).toBe('upload_offset_mismatch')
  })

  it('a reload resumes the same file and sends only the rest', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.seed('old', { size: 10, offset: 4 })
    saveUpload({
      sessionId: 'old',
      owner: null,
      name: 'a.png',
      size: 10,
      lastModified: 1_000,
      chunkMax: 4,
      expiresAt: null,
    })

    await uploadFile(makeFile(10), { api, owner: null, onProgress: () => undefined, clock })

    expect(s.calls.start).toHaveLength(0)
    expect(s.calls.put.map((p) => p.range)).toEqual(['bytes 4-7/10', 'bytes 8-9/10'])
    expect(s.calls.complete).toEqual(['old'])
  })

  it('a stored session past its expires_at is not resumed', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.seed('old', { size: 10, offset: 4 })
    saveUpload({
      sessionId: 'old',
      owner: null,
      name: 'a.png',
      size: 10,
      lastModified: 1_000,
      chunkMax: 4,
      expiresAt: Date.now() - 1,
    })

    await uploadFile(makeFile(10), { api, owner: null, onProgress: () => undefined, clock })

    expect(s.calls.head).toHaveLength(0)
    expect(s.calls.start).toHaveLength(1)
  })

  it('a different file with the same name starts over', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.seed('old', { size: 10, offset: 4 })
    saveUpload({
      sessionId: 'old',
      owner: null,
      name: 'a.png',
      size: 10,
      lastModified: 1_000,
      chunkMax: 4,
      expiresAt: null,
    })

    await uploadFile(makeFile(10, 'a.png', 2_000), { api, owner: null, onProgress: () => undefined, clock })

    expect(s.calls.start).toHaveLength(1)
    expect(s.calls.put[0]?.range).toBe('bytes 0-3/10')
  })

  it('an expired session starts over', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    saveUpload({
      sessionId: 'gone',
      owner: null,
      name: 'a.png',
      size: 10,
      lastModified: 1_000,
      chunkMax: 4,
      expiresAt: null,
    })

    await uploadFile(makeFile(10), { api, owner: null, onProgress: () => undefined, clock })

    expect(s.calls.head).toEqual(['gone'])
    expect(s.calls.start).toHaveLength(1)
    expect(s.calls.put[0]?.range).toBe('bytes 0-3/10')
  })

  it('quota exceeded stops at once and drops the session', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.faults.put.push(413)

    const error = await uploadFile(makeFile(10), { api, owner: null, onProgress: () => undefined, clock }).catch(
      (e: unknown) => e,
    )

    expect((error as ApiError).code).toBe('storage_quota_exceeded')
    expect(s.calls.put).toHaveLength(1)
    expect(findUpload(null, makeFile(10))).toBeNull()
  })

  it('an unsupported type stops at once', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.faults.complete.push(415)

    const error = await uploadFile(makeFile(4), { api, owner: null, onProgress: () => undefined, clock }).catch(
      (e: unknown) => e,
    )

    expect((error as ApiError).code).toBe('unsupported_media_type')
    expect(s.calls.complete).toHaveLength(1)
    expect(findUpload(null, makeFile(4))).toBeNull()
  })

  it('eight failures in a row stall and keep the session', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.faults.put.push(...Array<'network'>(8).fill('network'))

    const error = await drive(
      clock,
      uploadFile(makeFile(10), { api, owner: null, onProgress: () => undefined, clock }).catch((e: unknown) => e),
    )

    expect(error).toBeInstanceOf(UploadStalled)
    expect(findUpload(null, makeFile(10))?.sessionId).toBe('up-1')
  })

  it('sends the content range with an inclusive end and the chunk raw', async () => {
    const s = mockUploadServer({ chunkMax: 4 })

    await uploadFile(makeFile(6), { api, owner: null, onProgress: () => undefined, clock })

    for (const put of s.calls.put) {
      const [, start, end] = /^bytes (\d+)-(\d+)\/6$/.exec(put.range) ?? []
      expect(Number(end) - Number(start) + 1).toBe(put.length)
      expect(put.contentType).toBe('application/octet-stream')
    }
  })

  it('retries a 408, and a 429 waits for Retry-After', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.faults.put.push(408, { status: 429, retryAfter: 45 })
    let done = false
    const upload = uploadFile(makeFile(4), { api, owner: null, onProgress: () => undefined, clock }).then(() => {
      done = true
    })

    await vi.waitFor(() => {
      expect(clock.pending()).toBe(1)
    })
    clock.advance(30_000) // past any back-off, so the 408 retries
    await vi.waitFor(() => {
      expect(s.calls.put).toHaveLength(2)
      expect(clock.pending()).toBe(1)
    })
    clock.advance(44_999)
    await new Promise((resolve) => setTimeout(resolve, 20))
    expect(s.calls.put).toHaveLength(2)
    clock.advance(1)
    await upload

    expect(done).toBe(true)
    expect(s.calls.put).toHaveLength(3)
  })

  it('sends an idempotency key on the start and reuses it on retry', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.faults.start.push('network')

    await drive(clock, uploadFile(makeFile(4), { api, owner: null, onProgress: () => undefined, clock }))

    expect(s.calls.start).toHaveLength(2)
    expect(s.calls.start[0]?.key).toBeTruthy()
    expect(s.calls.start[1]?.key).toBe(s.calls.start[0]?.key)
  })

  it('a timed-out complete reads the media and returns it when processing', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.faults.complete.push(408)
    s.setCompleteStatus('processing')

    const media = await uploadFile(makeFile(4), { api, owner: null, onProgress: () => undefined, clock })

    expect(media.status).toBe('processing')
    expect(s.calls.complete).toHaveLength(1)
  })

  it('a lost complete answer sends complete again when the asset is not there yet', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.faults.complete.push('network')
    s.faults.media.push(404)

    const media = await drive(clock, uploadFile(makeFile(4), { api, owner: null, onProgress: () => undefined, clock }))

    expect(media.status).toBe('ready')
    expect(s.calls.complete).toHaveLength(2)
  })

  it('an abort stops after the request in flight and keeps the session', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    const controller = new AbortController()
    const upload = uploadFile(makeFile(10), {
      api,
      owner: null,
      signal: controller.signal,
      onProgress: (sent) => {
        if (sent === 4) controller.abort()
      },
      clock,
    })

    await expect(upload).rejects.toMatchObject({ name: 'AbortError' })
    expect(s.calls.put).toHaveLength(1)
    expect(findUpload(null, makeFile(10))?.sessionId).toBe('up-1')
  })

  it('never writes a session id to localStorage', async () => {
    mockUploadServer({ chunkMax: 4 })
    const spy = vi.spyOn(Storage.prototype, 'setItem')

    await uploadFile(makeFile(10), { api, owner: null, onProgress: () => undefined, clock })

    expect(spy.mock.contexts.every((c) => c === sessionStorage)).toBe(true)
    expect(localStorage.getItem(UPLOADS_KEY)).toBeNull()
    spy.mockRestore()
  })
})
