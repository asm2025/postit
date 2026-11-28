import { http, HttpResponse } from 'msw'
import type { components } from '@/api/schema'
import { accountFixture, API, platformFixture, postFixture, type Post } from './fixtures'
import { server } from './server'

type Account = components['schemas']['AccountDto']
type Platform = components['schemas']['AgentDescriptor']

/** What a call does instead of answering normally. */
export interface PostFault {
  status: number
  code: string
}

interface CreateBody {
  text?: string
  link?: string | null
  tags?: string[]
  campaign_id?: string | null
  disclose_ai_generated?: boolean
  targets?: string[]
  media?: { media_id: string; position?: number; alt_text?: string | null }[]
}

interface Write {
  id: string
  account?: string
  body: Record<string, unknown> | null
  ifMatch: string | null
}

const page = <T>(data: T[]) => ({ data, page: 1, page_size: 100, total: data.length })
const problem = (fault: PostFault) =>
  HttpResponse.json(
    { code: fault.code, status: fault.status },
    { status: fault.status, headers: { 'Content-Type': 'application/problem+json' } },
  )

/**
 * A posts backend with the server's rules that matter to the composer: every write bumps the version, the
 * `ETag` is an opaque string, and a write whose `If-Match` is not the current `ETag` is a `412 version_conflict`.
 * The accounts, platforms, and campaigns the composer reads alongside are scripted too.
 */
export function mockPostsServer(opts: { post?: Post; accounts?: Account[]; platforms?: Platform[] } = {}) {
  let post: Post | null = opts.post ?? null
  let counter = 0
  const accounts = opts.accounts ?? []
  const platforms = opts.platforms ?? [platformFixture('p1', 'Chirper')]
  const calls = {
    creates: [] as Write[],
    patches: [] as Write[],
    puts: [] as Write[],
    overrideDeletes: [] as Write[],
    deletes: [] as Write[],
    gets: 0,
    lists: [] as string[],
  }
  const faults = {
    create: [] as (PostFault | 'ok')[],
    patch: [] as (PostFault | 'ok')[],
    put: [] as (PostFault | 'ok')[],
    overrideDelete: [] as (PostFault | 'ok')[],
    del: [] as (PostFault | 'ok')[],
  }
  const pop = (route: keyof typeof faults) => {
    const fault = faults[route].shift()
    return fault === 'ok' ? undefined : fault
  }
  const etagOf = (p: Post) => `"v${String(p.version)}-t${String(p.version)}"`
  const answer = (p: Post, status = 200) => HttpResponse.json(p, { status, headers: { ETag: etagOf(p) } })
  const bump = (over: Partial<Post> = {}): Post => {
    if (!post) throw new Error('no post')
    post = { ...post, ...over, version: post.version + 1, updated_at: `2030-01-02T00:00:0${String(++counter % 10)}Z` }
    return post
  }
  const stale = (request: Request): Response | null => {
    const ifMatch = request.headers.get('If-Match')
    if (ifMatch === null) return problem({ status: 428, code: 'precondition_required' })
    if (!post || ifMatch !== etagOf(post)) return problem({ status: 412, code: 'version_conflict' })
    return null
  }
  const mediaOf = (body: unknown): Post['media'] =>
    (body as { media?: { media_id: string; position?: number; alt_text?: string | null }[] }).media?.map((m, i) => ({
      media_id: m.media_id,
      position: m.position ?? i,
      alt_text: m.alt_text ?? null,
    })) ?? []

  server.use(
    http.get(`${API}/api/v1/accounts`, () => HttpResponse.json(page(accounts))),
    http.get(`${API}/api/v1/platforms`, () => HttpResponse.json(platforms)),
    http.get(`${API}/api/v1/campaigns`, () => HttpResponse.json(page([]))),
    http.get(`${API}/api/v1/posts`, ({ request }) => {
      calls.lists.push(new URL(request.url).search)
      return HttpResponse.json(page(post ? [post] : []))
    }),
    http.post(`${API}/api/v1/posts`, async ({ request }) => {
      const body = (await request.json()) as CreateBody
      calls.creates.push({ id: '', body: { ...body }, ifMatch: request.headers.get('If-Match') })
      const fault = pop('create')
      if (fault) return problem(fault)
      post = postFixture({
        id: 'p-new',
        text: body.text ?? '',
        link: body.link ?? null,
        tags: body.tags ?? [],
        campaign_id: body.campaign_id ?? null,
        disclose_ai_generated: body.disclose_ai_generated ?? false,
        targets: body.targets ?? [],
        media: mediaOf(body),
      })
      return answer(post, 201)
    }),
    http.get(`${API}/api/v1/posts/:id`, () => {
      calls.gets += 1
      return post ? answer(post) : problem({ status: 404, code: 'not_found' })
    }),
    http.patch(`${API}/api/v1/posts/:id`, async ({ request, params }) => {
      const body = (await request.json()) as Record<string, unknown>
      calls.patches.push({ id: String(params.id), body, ifMatch: request.headers.get('If-Match') })
      const fault = pop('patch')
      if (fault) return problem(fault)
      const conflict = stale(request)
      if (conflict) return conflict
      const next: Partial<Post> = {}
      for (const k of ['text', 'link', 'tags', 'campaign_id', 'disclose_ai_generated', 'targets'] as const) {
        if (k in body) (next as Record<string, unknown>)[k] = body[k]
      }
      if ('media' in body) next.media = mediaOf(body)
      return answer(bump(next))
    }),
    http.put(`${API}/api/v1/posts/:id/overrides/:account`, async ({ request, params }) => {
      const body = (await request.json()) as Record<string, unknown>
      calls.puts.push({
        id: String(params.id),
        account: String(params.account),
        body,
        ifMatch: request.headers.get('If-Match'),
      })
      const fault = pop('put')
      if (fault) return problem(fault)
      const conflict = stale(request)
      if (conflict) return conflict
      const entry = {
        account_id: String(params.account),
        patch: (body.patch ?? {}) as Post['overrides'][number]['patch'],
        options: (body.options ?? {}) as Post['overrides'][number]['options'],
        updated_at: '2030-01-02T00:00:00Z',
      }
      const rest = (post?.overrides ?? []).filter((o) => o.account_id !== entry.account_id)
      return answer(bump({ overrides: [...rest, entry] }))
    }),
    http.delete(`${API}/api/v1/posts/:id/overrides/:account`, ({ request, params }) => {
      calls.overrideDeletes.push({
        id: String(params.id),
        account: String(params.account),
        body: null,
        ifMatch: request.headers.get('If-Match'),
      })
      const fault = pop('overrideDelete')
      if (fault) return problem(fault)
      const conflict = stale(request)
      if (conflict) return conflict
      const had = (post?.overrides ?? []).some((o) => o.account_id === params.account)
      if (!had) return problem({ status: 404, code: 'not_found' })
      return answer(bump({ overrides: (post?.overrides ?? []).filter((o) => o.account_id !== params.account) }))
    }),
    http.delete(`${API}/api/v1/posts/:id`, ({ request, params }) => {
      calls.deletes.push({ id: String(params.id), body: null, ifMatch: request.headers.get('If-Match') })
      const fault = pop('del')
      if (fault) return problem(fault)
      const conflict = stale(request)
      if (conflict) return conflict
      post = null
      return new HttpResponse(null, { status: 204 })
    }),
  )

  return {
    calls,
    faults,
    /** The post as the server holds it. */
    current: () => post,
    /** A change made somewhere else (another tab, a delegate): the version moves and the client does not know. */
    externalEdit: (over: Partial<Post>) => bump(over),
    etag: () => (post ? etagOf(post) : null),
  }
}

export { accountFixture }
