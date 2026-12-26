import { delay, http, HttpResponse } from 'msw'
import type { components } from '@/api/schema'
import { API } from './fixtures'
import { server } from './server'

type Media = components['schemas']['MediaDto']

/** What one call of a route does instead of its normal answer. */
export type Fault =
  /** The normal answer, for a call that should not fail between two that do. */
  | 'ok'
  /** Never answers, so a test can act while the call is in flight. */
  | 'hang'
  | 'network'
  /** The server stores the chunk, then the answer is lost. */
  | 'stored-then-network'
  | number
  | { status: number; code?: string; retryAfter?: number }

export interface UploadSession {
  filename: string
  size: number
  offset: number
}

const CODES: Partial<Record<number, string>> = {
  404: 'not_found',
  408: 'request_timeout',
  409: 'upload_offset_mismatch',
  413: 'storage_quota_exceeded',
  415: 'unsupported_media_type',
  429: 'rate_limited',
  500: 'internal',
  503: 'internal',
}

function problem(fault: Exclude<Fault, 'ok' | 'hang' | 'network' | 'stored-then-network'>) {
  const f = typeof fault === 'number' ? { status: fault } : fault
  const headers: Record<string, string> = { 'Content-Type': 'application/problem+json' }
  if (f.retryAfter !== undefined) headers['Retry-After'] = String(f.retryAfter)
  return HttpResponse.json(
    { code: f.code ?? CODES[f.status] ?? 'internal', status: f.status },
    { status: f.status, headers },
  )
}

export function mediaFixture(over: Partial<Media> = {}): Media {
  return {
    id: 'm1',
    kind: 'image',
    status: 'ready',
    bytes: 10,
    has_thumbnail: true,
    animated: false,
    created_at: '2030-01-01T00:00:00Z',
    original_filename: 'a.png',
    mime: 'image/png',
    width: 100,
    height: 50,
    ...over,
  }
}

/**
 * A scripted media-upload backend that keeps one byte offset per session. `faults` queue what the
 * next calls of a route do instead of the normal answer, one entry per call.
 */
export function mockUploadServer(opts: { chunkMax?: number; expiresAt?: string | null } = {}) {
  const chunkMax = opts.chunkMax ?? 4
  const sessions = new Map<string, UploadSession>()
  const faults = {
    start: [] as Fault[],
    head: [] as Fault[],
    put: [] as Fault[],
    complete: [] as Fault[],
    media: [] as Fault[],
  }
  const calls = {
    start: [] as { key: string | null; body: { filename: string; size: number }; owner: string | null }[],
    head: [] as string[],
    put: [] as { id: string; range: string; length: number; contentType: string | null; owner: string | null }[],
    complete: [] as string[],
    deleted: [] as string[],
    /** Start and complete calls in order, to show one upload ends before the next begins. */
    events: [] as string[],
  }
  let nextId = 1
  let completeStatus: Media['status'] = 'ready'

  const pop = (route: keyof typeof faults) => {
    const fault = faults[route].shift()
    return fault === 'ok' ? undefined : fault
  }
  const session = (id: string | readonly string[] | undefined) => sessions.get(String(id))
  const gone = () => problem(404)

  server.use(
    http.post(`${API}/api/v1/media/uploads`, async ({ request }) => {
      const body = (await request.json()) as { filename: string; size: number }
      calls.events.push(`start:${body.filename}`)
      calls.start.push({
        key: request.headers.get('Idempotency-Key'),
        body,
        owner: request.headers.get('X-Postit-Act-As'),
      })
      const fault = pop('start')
      if (fault === 'network') return HttpResponse.error()
      if (fault !== undefined && fault !== 'stored-then-network' && fault !== 'hang') return problem(fault)
      const id = `up-${String(nextId++)}`
      sessions.set(id, { filename: body.filename, size: body.size, offset: 0 })
      return HttpResponse.json(
        { id, size: body.size, offset: 0, chunk_max: chunkMax, expires_at: opts.expiresAt ?? null },
        { status: 201 },
      )
    }),
    http.head(`${API}/api/v1/media/uploads/:id`, ({ params }) => {
      calls.head.push(String(params.id))
      const fault = pop('head')
      if (fault === 'network') return HttpResponse.error()
      if (fault !== undefined && fault !== 'stored-then-network' && fault !== 'hang') return problem(fault)
      const s = session(params.id)
      if (!s) return new HttpResponse(null, { status: 404 })
      return new HttpResponse(null, {
        status: 200,
        headers: { 'Upload-Offset': String(s.offset), 'Upload-Length': String(s.size) },
      })
    }),
    http.put(`${API}/api/v1/media/uploads/:id`, async ({ request, params }) => {
      const body = await request.arrayBuffer()
      const range = request.headers.get('Content-Range') ?? ''
      calls.put.push({
        id: String(params.id),
        range,
        length: body.byteLength,
        contentType: request.headers.get('Content-Type'),
        owner: request.headers.get('X-Postit-Act-As'),
      })
      const fault = pop('put')
      if (fault === 'hang') await delay('infinite')
      if (fault === 'network') return HttpResponse.error()
      const s = session(params.id)
      if (!s) return gone()
      const m = /^bytes (\d+)-(\d+)\/(\d+)$/.exec(range)
      if (fault !== undefined && fault !== 'stored-then-network' && fault !== 'hang') return problem(fault)
      if (!m) return problem({ status: 422, code: 'validation_failed' })
      const [start, end] = [Number(m[1]), Number(m[2])]
      if (start !== s.offset) return problem(409)
      if (end - start + 1 !== body.byteLength || body.byteLength > chunkMax) {
        return problem({ status: 422, code: 'validation_failed' })
      }
      s.offset = end + 1
      if (fault === 'stored-then-network') return HttpResponse.error()
      return HttpResponse.json({ offset: s.offset })
    }),
    http.post(`${API}/api/v1/media/uploads/:id/complete`, ({ params }) => {
      calls.events.push(`complete:${String(params.id)}`)
      calls.complete.push(String(params.id))
      const fault = pop('complete')
      if (fault === 'network') return HttpResponse.error()
      if (fault !== undefined && fault !== 'stored-then-network' && fault !== 'hang') return problem(fault)
      const s = session(params.id)
      if (!s) return gone()
      if (s.offset < s.size) return problem(409)
      return HttpResponse.json(mediaFixture({ id: String(params.id), status: completeStatus, bytes: s.size }))
    }),
    http.get(`${API}/api/v1/media/:id`, ({ params }) => {
      const fault = pop('media')
      if (fault === 'network') return HttpResponse.error()
      if (fault !== undefined && fault !== 'stored-then-network' && fault !== 'hang') return problem(fault)
      const s = session(params.id)
      if (!s) return gone()
      return HttpResponse.json(mediaFixture({ id: String(params.id), status: completeStatus }))
    }),
    http.delete(`${API}/api/v1/media/:id`, ({ params }) => {
      calls.deleted.push(String(params.id))
      sessions.delete(String(params.id))
      return new HttpResponse(null, { status: 204 })
    }),
  )

  return {
    sessions,
    faults,
    calls,
    /** The status the finished asset reports (a slow check shows `processing`). */
    setCompleteStatus: (status: Media['status']) => {
      completeStatus = status
    },
    /** Pretends a session was left open with `offset` bytes stored. */
    seed(id: string, over: Partial<UploadSession> & { size: number }) {
      sessions.set(id, { filename: 'a.png', offset: 0, ...over })
    },
  }
}
