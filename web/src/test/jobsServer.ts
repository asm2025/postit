import { delay, http, HttpResponse } from 'msw'
import type { components } from '@/api/schema'
import type { Delivery } from '@/features/queue/deliveryStates'
import { accountFixture, API, meFixture, platformFixture, preferencesFixture } from './fixtures'
import { server } from './server'

type Job = components['schemas']['PublishJobDto']
type Account = components['schemas']['AccountDto']
type Platform = components['schemas']['AgentDescriptor']

export function deliveryFixture(over: Partial<Delivery> = {}): Delivery {
  return {
    id: 'd1',
    job_id: 'j1',
    post_id: 'p1',
    account_id: 'a1',
    operation: 'publish',
    state: 'pending',
    attempt_count: 0,
    tries: 0,
    last_tried_at: null,
    smaller_copies: [],
    ...over,
  }
}

export function jobFixture(over: Partial<Job> = {}): Job {
  return {
    id: 'j1',
    post_id: 'p1',
    post_version: 1,
    scheduled_at: '2036-06-01T09:30:00Z',
    native_schedule: false,
    dry_run: false,
    status: 'publishing',
    version: 1,
    created_at: '2030-01-01T00:00:00Z',
    created_by: null,
    text_head: 'Spring sale starts',
    campaign_id: null,
    account_ids: ['a1'],
    deliveries: [deliveryFixture()],
    ...over,
  }
}

export interface JobFault {
  status: number
  code: string
}

/** The job routes of the publishing REST surface, with the one job, its ETag, and a record of each write. */
export function mockJobServer(
  opts: {
    job?: Job
    accounts?: Account[]
    platforms?: Platform[]
    delegates?: { id: string; name: string }[]
    me?: string
    /** The saved zone the preferences read answers; UTC by default. */
    timezone?: string | null
    /** A promise the preferences read waits on. */
    preferencesGate?: Promise<void>
    /** A promise the reschedule answer waits on. */
    patchGate?: Promise<void>
  } = {},
) {
  let job = opts.job ?? jobFixture()
  const calls = {
    gets: 0,
    patches: [] as { ifMatch: string | null; body: unknown }[],
    cancels: 0,
    deliveryCancels: [] as string[],
    retries: [] as { id: string; body: unknown }[],
    resolves: [] as { id: string; body: unknown }[],
    agreements: [] as { id: string; body: unknown }[],
  }
  const faults = {
    patch: [] as JobFault[],
    retry: [] as JobFault[],
    resolve: [] as JobFault[],
    agree: [] as JobFault[],
    deliveryCancel: [] as JobFault[],
  }
  const answers = {
    cancelReport: { canceled: [] as string[], requested: [] as string[], not_cancelable: [] as string[] },
    moved: { moved: [] as string[], failed: [] as string[] },
    getDelay: 0,
  }
  const etagOf = (j: Job) => `"v${String(j.version)}-t${String(j.version)}"`
  const problem = (f: JobFault) =>
    HttpResponse.json(
      { code: f.code, status: f.status },
      { status: f.status, headers: { 'Content-Type': 'application/problem+json' } },
    )

  server.use(
    http.get(`${API}/api/v1/me`, () => HttpResponse.json(meFixture({ id: opts.me ?? 'me' }))),
    http.get(`${API}/api/v1/me/preferences`, async () => {
      if (opts.preferencesGate) await opts.preferencesGate
      return HttpResponse.json(preferencesFixture({ timezone: opts.timezone === undefined ? 'UTC' : opts.timezone }))
    }),
    http.get(`${API}/api/v1/accounts`, () => {
      const data = opts.accounts ?? [accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' })]
      return HttpResponse.json({ data, page: 1, page_size: 100, total: data.length })
    }),
    http.get(`${API}/api/v1/platforms`, () => HttpResponse.json(opts.platforms ?? [platformFixture('p1', 'Chirper')])),
    http.get(`${API}/api/v1/platforms/:id/icon`, () => new HttpResponse(null, { status: 404 })),
    http.get(`${API}/api/v1/delegations`, () => {
      const data = (opts.delegates ?? []).map((d) => ({
        id: `g-${d.id}`,
        delegate: { id: d.id, display_name: d.name, status: 'active' },
        owner: { id: 'owner', display_name: 'Olive Owner', status: 'active' },
        level: 'edit',
        all_accounts: true,
        account_ids: [],
        created_at: 'x',
        updated_at: 'x',
      }))
      return HttpResponse.json({ data, page: 1, page_size: 100, total: data.length })
    }),
    http.get(`${API}/api/v1/publish-jobs/:id`, async () => {
      calls.gets += 1
      if (answers.getDelay) await delay(answers.getDelay)
      return HttpResponse.json(job, { headers: { ETag: etagOf(job) } })
    }),
    http.patch(`${API}/api/v1/publish-jobs/:id`, async ({ request }) => {
      calls.patches.push({ ifMatch: request.headers.get('If-Match'), body: await request.json() })
      if (opts.patchGate) await opts.patchGate
      const fault = faults.patch.shift()
      if (fault) return problem(fault)
      return HttpResponse.json(answers.moved)
    }),
    http.post(`${API}/api/v1/publish-jobs/:id/cancel`, () => {
      calls.cancels += 1
      return HttpResponse.json(answers.cancelReport)
    }),
    http.post(`${API}/api/v1/deliveries/:id/cancel`, ({ params }) => {
      calls.deliveryCancels.push(String(params.id))
      const fault = faults.deliveryCancel.shift()
      if (fault) return problem(fault)
      return HttpResponse.json(answers.cancelReport)
    }),
    http.post(`${API}/api/v1/deliveries/:id/retry`, async ({ request, params }) => {
      calls.retries.push({ id: String(params.id), body: await request.json() })
      const fault = faults.retry.shift()
      if (fault) return problem(fault)
      return HttpResponse.json(job.deliveries.find((d) => d.id === params.id) ?? deliveryFixture())
    }),
    http.post(`${API}/api/v1/deliveries/:id/agree-smaller-copies`, async ({ request, params }) => {
      calls.agreements.push({ id: String(params.id), body: await request.json() })
      const fault = faults.agree.shift()
      if (fault) return problem(fault)
      return HttpResponse.json(job.deliveries.find((d) => d.id === params.id) ?? deliveryFixture())
    }),
    http.post(`${API}/api/v1/deliveries/:id/resolve`, async ({ request, params }) => {
      calls.resolves.push({ id: String(params.id), body: await request.json() })
      const fault = faults.resolve.shift()
      if (fault) return problem(fault)
      return HttpResponse.json(job.deliveries.find((d) => d.id === params.id) ?? deliveryFixture())
    }),
  )

  return {
    calls,
    faults,
    answers,
    current: () => job,
    /** The server's job changes (a delivery moves on): the version goes up. */
    update: (over: Partial<Job>) => {
      job = { ...job, ...over, version: job.version + 1 }
    },
    etag: () => etagOf(job),
  }
}
