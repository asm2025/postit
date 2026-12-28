import { onlineManager, useQueryClient, type QueryClient } from '@tanstack/react-query'
import { act, waitFor } from '@testing-library/react'
import { useEffect } from 'react'
import { http, HttpResponse } from 'msw'
import { usePostCached } from '@/features/compose/queries'
import { addDays } from '@/lib/zone'
import { API, postFixture } from '@/test/fixtures'
import { createTestClock, type TestClock } from '@/test/clock'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { wsKey, type WsKey } from '@/workspace/keys'
import { dragTarget } from './moves'
import { rangeOf, viewDays } from './range'
import {
  applyPending,
  calendarKey,
  useCalendarPost,
  useCalendarRanges,
  useMoveCalendarItem,
  usePendingMoves,
  type CalendarItem,
  type MoveResult,
} from './queries'

const START = Date.parse('2026-12-20T03:00:00Z')
const R1 = { from: '2026-12-19T00:00:00.000Z', to: '2026-12-24T00:00:00.000Z' }
const R2 = { from: '2026-12-20T00:00:00.000Z', to: '2026-12-25T00:00:00.000Z' }

function itemFixture(over: Partial<CalendarItem> = {}): CalendarItem {
  return {
    kind: 'job',
    job_id: 'j1',
    post_id: 'p1',
    scheduled_at: '2026-12-20T10:00:00Z',
    status: 'scheduled',
    campaign_id: null,
    campaign_color: null,
    text_head: 'Spring sale starts',
    account_ids: ['a1'],
    etag: '"v1"',
    ...over,
  }
}

function deferred() {
  let resolve!: () => void
  const promise = new Promise<void>((r) => {
    resolve = r
  })
  return { promise, resolve }
}

const problem = (status: number, code: string, extra: Record<string, unknown> = {}) =>
  HttpResponse.json({ code, status, ...extra }, { status, headers: { 'Content-Type': 'application/problem+json' } })

function calendarApi(initial: CalendarItem[]) {
  let items = initial
  let hold: Promise<void> | null = null
  const calls: { from: string; to: string }[] = []
  server.use(
    http.get(`${API}/api/v1/calendar`, async ({ request }) => {
      const url = new URL(request.url)
      const from = url.searchParams.get('from') ?? ''
      const to = url.searchParams.get('to') ?? ''
      calls.push({ from, to })
      if (hold) await hold
      return HttpResponse.json({
        items: items.filter(
          (i) => Date.parse(i.scheduled_at) >= Date.parse(from) && Date.parse(i.scheduled_at) < Date.parse(to),
        ),
      })
    }),
  )
  return {
    calls,
    setItems(next: CalendarItem[]) {
      items = next
    },
    setHold(p: Promise<void> | null) {
      hold = p
    },
  }
}

interface PatchCall {
  id: string
  ifMatch: string | null
  body: unknown
}

function patchApi(handler: (call: PatchCall) => Response | Promise<Response>) {
  const calls: PatchCall[] = []
  server.use(
    http.patch(`${API}/api/v1/publish-jobs/:id`, async ({ request, params }) => {
      const call: PatchCall = {
        id: String(params.id),
        ifMatch: request.headers.get('If-Match'),
        body: await request.json(),
      }
      calls.push(call)
      return handler(call)
    }),
  )
  return calls
}

interface ProbeHandle {
  ranges?: ReturnType<typeof useCalendarRanges>
  move?: ReturnType<typeof useMoveCalendarItem>
  pending?: ReturnType<typeof usePendingMoves>
  qc?: QueryClient
}

function Probe({ ranges, onValue }: { ranges: { from: string; to: string }[]; onValue: (value: ProbeHandle) => void }) {
  const value = useCalendarRanges(ranges)
  const move = useMoveCalendarItem()
  const pending = usePendingMoves()
  const qc = useQueryClient()
  useEffect(() => {
    onValue({ ranges: value, move, pending, qc })
  }, [onValue, value, move, pending, qc])
  return null
}

function setup(ranges: { from: string; to: string }[], clock: TestClock = createTestClock(START)) {
  const handle: ProbeHandle = {}
  renderApp(
    <Probe
      ranges={ranges}
      onValue={(value) => {
        Object.assign(handle, value)
      }}
    />,
    { clock },
  )
  return { handle, clock }
}

async function loaded(handle: ProbeHandle, count = 1) {
  await waitFor(() => {
    expect(handle.ranges?.isPending).toBe(false)
    expect(handle.ranges?.items.length).toBeGreaterThanOrEqual(count)
  })
}

const keyFn: WsKey = (...parts) => wsKey(null, ...parts)

function cached(handle: ProbeHandle, range: { from: string; to: string }) {
  return handle.qc!.getQueryData<{ items: CalendarItem[] }>(calendarKey(keyFn, range.from, range.to))
}

describe('calendar queries', () => {
  const originalTz = process.env.TZ
  beforeAll(() => {
    process.env.TZ = 'America/Los_Angeles'
  })
  afterAll(() => {
    process.env.TZ = originalTz
  })
  afterEach(() => {
    onlineManager.setOnline(true)
  })

  it('shows the item on its new day in every range while the move is pending', async () => {
    const item = itemFixture()
    calendarApi([item])
    const gate = deferred()
    patchApi(async () => {
      await gate.promise
      return HttpResponse.json({ moved: ['d1'], failed: [] })
    })
    const { handle } = setup([R1, R2])
    await loaded(handle)
    await waitFor(() => {
      expect(handle.pending?.size).toBe(0)
      expect(cached(handle, R1)?.items).toHaveLength(1)
      expect(cached(handle, R2)?.items).toHaveLength(1)
    })

    const move = handle.move!.mutateAsync({ item, at: { local: '2026-12-21T10:00:00', zone: 'UTC' } })
    await waitFor(() => {
      expect(handle.pending?.has('j1')).toBe(true)
    })
    for (const range of [R1, R2]) {
      const data = cached(handle, range)!
      expect(data.items[0].scheduled_at).toBe('2026-12-20T10:00:00Z')
      const overlay = applyPending(data.items, handle.pending!, range.from, range.to)
      expect(overlay).toHaveLength(1)
      expect(overlay[0]).toMatchObject({
        pending: true,
        item: { job_id: 'j1', scheduled_at: '2026-12-21T10:00:00.000Z' },
      })
    }
    gate.resolve()
    await expect(move).resolves.toEqual({ kind: 'moved', held: 0 })
  })

  it('keeps the item pending until the refetch lands', async () => {
    const oldItem = itemFixture()
    const newItem = itemFixture({ scheduled_at: '2026-12-21T10:00:00Z', etag: '"v2"' })
    const cal = calendarApi([oldItem])
    patchApi(() => HttpResponse.json({ moved: ['d1'], failed: [] }))
    const { handle } = setup([R1])
    await loaded(handle)
    await waitFor(() => {
      expect(cached(handle, R1)?.items[0]?.scheduled_at).toBe('2026-12-20T10:00:00Z')
    })

    const gate = deferred()
    cal.setItems([newItem])
    cal.setHold(gate.promise)
    let settled = false
    const move = handle
      .move!.mutateAsync({ item: oldItem, at: { local: '2026-12-21T10:00:00', zone: 'UTC' } })
      .then((r) => {
        settled = true
        return r
      })
    await waitFor(() => {
      expect(cal.calls.length).toBeGreaterThanOrEqual(2)
    })
    expect(handle.pending?.has('j1')).toBe(true)
    expect(settled).toBe(false)

    gate.resolve()
    await expect(move).resolves.toEqual({ kind: 'moved', held: 0 })
    await waitFor(() => {
      expect(handle.pending?.size ?? 0).toBe(0)
      expect(handle.ranges?.items[0]?.scheduled_at).toBe('2026-12-21T10:00:00Z')
    })
  })

  it('a failed move does not undo another', async () => {
    const a = itemFixture({ job_id: 'j1', scheduled_at: '2026-12-20T10:00:00Z' })
    const b = itemFixture({ job_id: 'j2', scheduled_at: '2026-12-20T11:00:00Z' })
    calendarApi([a, b])
    const gate = deferred()
    patchApi(async (call) => {
      if (call.id === 'j1') return problem(409, 'not_reschedulable')
      await gate.promise
      return HttpResponse.json({ moved: [], failed: [] })
    })
    const { handle } = setup([R1])
    await loaded(handle, 2)

    const first = handle.move!.mutateAsync({ item: a, at: { local: '2026-12-21T10:00:00', zone: 'UTC' } })
    const second = handle.move!.mutateAsync({ item: b, at: { local: '2026-12-22T11:00:00', zone: 'UTC' } })
    await expect(first).resolves.toEqual({ kind: 'started' })
    await waitFor(() => {
      expect(handle.pending?.has('j2')).toBe(true)
    })
    expect(handle.pending?.has('j1')).toBe(false)
    const data = cached(handle, R1)!
    const overlay = applyPending(data.items, handle.pending!, R1.from, R1.to)
    expect(overlay.find((x) => x.item.job_id === 'j2')?.item.scheduled_at).toBe('2026-12-22T11:00:00.000Z')
    gate.resolve()
    await second
  })

  it('a refetch during a move does not pull the item back', async () => {
    const item = itemFixture()
    const cal = calendarApi([item])
    const gate = deferred()
    patchApi(async () => {
      await gate.promise
      return HttpResponse.json({ moved: ['d1'], failed: [] })
    })
    const { handle } = setup([R1])
    await loaded(handle)
    const move = handle.move!.mutateAsync({ item, at: { local: '2026-12-21T10:00:00', zone: 'UTC' } })
    await waitFor(() => {
      expect(handle.pending?.has('j1')).toBe(true)
    })
    await act(async () => {
      await handle.qc!.invalidateQueries({ queryKey: ['ws', 'own', 'publishJobs'] })
    })
    await waitFor(() => {
      expect(cal.calls.length).toBeGreaterThanOrEqual(2)
    })
    const data = cached(handle, R1)!
    expect(data.items[0].scheduled_at).toBe('2026-12-20T10:00:00Z')
    const overlay = applyPending(data.items, handle.pending!, R1.from, R1.to)
    expect(overlay[0].item.scheduled_at).toBe('2026-12-21T10:00:00.000Z')
    gate.resolve()
    await move
  })

  it('agenda chunks are separate requests', async () => {
    const ranges = [0, 30, 60].map((offset) => rangeOf(viewDays('agenda', addDays('2026-12-20', offset), 0), 'UTC'))
    const early = itemFixture({ job_id: 'j1', scheduled_at: '2026-12-25T10:00:00Z' })
    const late = itemFixture({ job_id: 'j2', scheduled_at: '2027-02-20T10:00:00Z' })
    const cal = calendarApi([early, late])
    const { handle } = setup(ranges)
    await loaded(handle, 2)

    expect(cal.calls).toHaveLength(3)
    const day = 24 * 60 * 60 * 1000
    for (const call of cal.calls) {
      expect((Date.parse(call.to) - Date.parse(call.from)) / day).toBeLessThanOrEqual(62)
    }
    expect(handle.ranges?.items.map((i) => i.job_id)).toEqual(['j1', 'j2'])
  })

  it('sends the wall time in the preference zone with the item etag', async () => {
    const item = itemFixture({
      scheduled_at: '2026-12-20T14:30:00Z',
      etag: '"v7-abc"',
    })
    calendarApi([item])
    const patches = patchApi(() => HttpResponse.json({ moved: ['d1'], failed: [] }))
    const { handle } = setup([R1])
    await loaded(handle)
    const result = await handle.move!.mutateAsync({
      item,
      at: { local: '2026-12-22T23:30:00', zone: 'Asia/Tokyo' },
    })
    expect(result).toEqual({ kind: 'moved', held: 0 })
    expect(patches[0]).toEqual({
      id: 'j1',
      ifMatch: '"v7-abc"',
      body: { at: { local: '2026-12-22T23:30:00', zone: 'Asia/Tokyo' } },
    })
  })

  it('rolls back on 409 not_reschedulable', async () => {
    const item = itemFixture()
    calendarApi([item])
    patchApi(() => problem(409, 'not_reschedulable'))
    const { handle } = setup([R1, R2])
    await loaded(handle)
    await waitFor(() => {
      expect(cached(handle, R2)?.items).toHaveLength(1)
    })
    const result = await handle.move!.mutateAsync({ item, at: { local: '2026-12-21T10:00:00', zone: 'UTC' } })
    expect(result).toEqual({ kind: 'started' })
    await waitFor(() => {
      expect(handle.pending?.size ?? 0).toBe(0)
    })
    for (const range of [R1, R2]) {
      const overlay = applyPending(cached(handle, range)!.items, handle.pending!, range.from, range.to)
      expect(overlay[0].item.scheduled_at).toBe('2026-12-20T10:00:00Z')
    }
  })

  it('rolls back on 412', async () => {
    const item = itemFixture()
    calendarApi([item])
    patchApi(() => problem(412, 'version_conflict'))
    const { handle } = setup([R1])
    await loaded(handle)
    const result = await handle.move!.mutateAsync({ item, at: { local: '2026-12-21T10:00:00', zone: 'UTC' } })
    expect(result).toEqual({ kind: 'changed' })
  })

  it('ambiguous time asks for a time', async () => {
    const item = itemFixture()
    calendarApi([item])
    patchApi(() =>
      problem(422, 'validation_failed', {
        violations: [
          {
            code: 'schedule_time_ambiguous',
            params: { local: '2026-03-08T02:30:00', earliest_offset: '-04:00', latest_offset: '-05:00' },
          },
        ],
      }),
    )
    const { handle } = setup([R1])
    await loaded(handle)
    const result = await handle.move!.mutateAsync({ item, at: { local: '2026-12-21T10:00:00', zone: 'UTC' } })
    expect(result).toMatchObject({
      kind: 'pickTime',
      violations: [{ code: 'schedule_time_ambiguous' }],
    })
    await waitFor(() => {
      expect(handle.pending?.size ?? 0).toBe(0)
    })
    const overlay = applyPending(cached(handle, R1)!.items, handle.pending!, R1.from, R1.to)
    expect(overlay[0].item.scheduled_at).toBe('2026-12-20T10:00:00Z')
  })

  it('a past time is refused with its violation', async () => {
    const item = itemFixture()
    calendarApi([item])
    patchApi(() =>
      problem(422, 'validation_failed', {
        violations: [{ code: 'schedule_in_past', params: {} }],
      }),
    )
    const { handle } = setup([R1])
    await loaded(handle)
    const result = await handle.move!.mutateAsync({ item, at: { local: '2026-12-21T10:00:00', zone: 'UTC' } })
    expect(result).toMatchObject({
      kind: 'refused',
      violations: [{ code: 'schedule_in_past' }],
    })
  })

  it('an offline browser refuses at once', async () => {
    const item = itemFixture()
    calendarApi([item])
    patchApi(() => HttpResponse.error())
    const { handle } = setup([R1])
    await loaded(handle)
    onlineManager.setOnline(false)
    const result = await handle.move!.mutateAsync({ item, at: { local: '2026-12-21T10:00:00', zone: 'UTC' } })
    expect(result.kind).toBe('offline')
    expect(handle.pending?.size ?? 0).toBe(0)
  })

  it.each([
    ['a dead network', () => HttpResponse.error(), 'offline'],
    ['a refusal', () => problem(409, 'not_reschedulable'), 'started'],
  ])('%s rolls back at once, however long the refetch takes', async (_what, answer, kind) => {
    const item = itemFixture()
    const cal = calendarApi([item])
    patchApi(answer)
    const { handle } = setup([R1])
    await loaded(handle)
    const gate = deferred()
    cal.setHold(gate.promise)
    let result: MoveResult | null = null
    void handle.move!.mutateAsync({ item, at: { local: '2026-12-21T10:00:00', zone: 'UTC' } }).then((r) => {
      result = r
    })
    // The held refetch never lands before this.
    await waitFor(() => {
      expect(result).toMatchObject({ kind })
      expect(handle.pending?.size).toBe(0)
    })
    expect(cal.calls.length).toBeGreaterThanOrEqual(2)
    gate.resolve()
  })

  it('applyPending keeps time order', () => {
    const a = itemFixture({ job_id: 'a', scheduled_at: '2026-12-20T09:00:00Z' })
    const b = itemFixture({ job_id: 'b', scheduled_at: '2026-12-19T12:00:00Z' })
    const c = itemFixture({ job_id: 'c', scheduled_at: '2026-12-20T15:00:00Z' })
    const pending = new Map([['b', { item: b, scheduledAt: '2026-12-20T12:00:00.000Z' }]])
    const out = applyPending([c, a], pending, R1.from, R1.to)
    expect(out.map((x) => x.item.job_id)).toEqual(['a', 'b', 'c'])
    expect(out[1].item.scheduled_at).toBe('2026-12-20T12:00:00.000Z')
  })

  it('a malformed time does not throw from mutateAsync', async () => {
    const api = patchApi(() => HttpResponse.json({ moved: ['d1'], failed: [] }))
    calendarApi([])
    const { handle } = setup([R1])
    await waitFor(() => {
      expect(handle.ranges?.isPending).toBe(false)
    })
    const item = itemFixture({ scheduled_at: 'not-a-date' })
    const result = await handle.move!.mutateAsync({ item, at: { local: 'not-a-date', zone: 'UTC' } })
    expect(result).toEqual({ kind: 'invalid' })
    expect(api).toHaveLength(0)
  })

  it('a malformed item date still moves at a valid wall time', async () => {
    const api = patchApi(() => HttpResponse.json({ moved: ['d1'], failed: [] }))
    calendarApi([])
    const { handle } = setup([R1])
    await waitFor(() => {
      expect(handle.ranges?.isPending).toBe(false)
    })
    const item = itemFixture({ scheduled_at: 'not-a-date' })
    const result = await handle.move!.mutateAsync({ item, at: { local: '2026-12-21T10:00:00', zone: 'UTC' } })
    expect(result).toEqual({ kind: 'moved', held: 0 })
    expect(api).toHaveLength(1)
  })

  it('reports held deliveries', async () => {
    const item = itemFixture()
    calendarApi([item])
    patchApi(() => HttpResponse.json({ moved: ['d1'], failed: ['d2', 'd3'] }))
    const { handle } = setup([R1])
    await loaded(handle)
    const result = await handle.move!.mutateAsync({ item, at: { local: '2026-12-21T10:00:00', zone: 'UTC' } })
    expect(result).toEqual({ kind: 'moved', held: 2 })
  })

  it('a move every platform refused is held, not moved', async () => {
    const item = itemFixture()
    calendarApi([item])
    patchApi(() => HttpResponse.json({ moved: [], failed: ['d1'] }))
    const { handle } = setup([R1])
    await loaded(handle)
    const result = await handle.move!.mutateAsync({ item, at: { local: '2026-12-21T10:00:00', zone: 'UTC' } })
    expect(result).toEqual({ kind: 'held', held: 1 })
  })

  it('ignores unknown kinds', async () => {
    const item = itemFixture()
    const occurrence = { ...itemFixture({ job_id: 'o1' }), kind: 'occurrence' } as unknown as CalendarItem
    calendarApi([occurrence, item])
    const { handle } = setup([R1])
    await loaded(handle)
    expect(handle.ranges?.items.map((i) => i.job_id)).toEqual(['j1'])
  })

  it('refreshes every 60 s while visible', async () => {
    const clock = createTestClock(START)
    const cal = calendarApi([itemFixture()])
    const { handle } = setup([R1], clock)
    await loaded(handle)
    expect(cal.calls).toHaveLength(1)

    act(() => {
      clock.advance(60_000)
    })
    await waitFor(() => {
      expect(cal.calls).toHaveLength(2)
    })

    Object.defineProperty(document, 'hidden', { configurable: true, get: () => true })
    try {
      act(() => {
        clock.advance(60_000)
      })
      expect(cal.calls).toHaveLength(2)
    } finally {
      Reflect.deleteProperty(document, 'hidden')
    }
  })

  it('the 60 s refresh leaves ranges that are off screen alone', async () => {
    const clock = createTestClock(START)
    const cal = calendarApi([itemFixture()])
    const { handle } = setup([R1], clock)
    await loaded(handle)
    await act(async () => {
      await handle.qc!.query({
        queryKey: calendarKey(keyFn, R2.from, R2.to),
        queryFn: () => {
          cal.calls.push(R2)
          return { items: [] }
        },
      })
    })
    expect(cal.calls).toEqual([R1, R2])

    act(() => {
      clock.advance(60_000)
    })
    await waitFor(() => {
      expect(cal.calls).toHaveLength(3)
    })
    expect(cal.calls[2]).toEqual(R1)
  })

  it('two concurrent moves each report their own result', async () => {
    const a = itemFixture({ job_id: 'j1' })
    const b = itemFixture({ job_id: 'j2', scheduled_at: '2026-12-20T11:00:00Z' })
    calendarApi([a, b])
    patchApi((call) =>
      call.id === 'j1' ? problem(409, 'not_reschedulable') : HttpResponse.json({ moved: ['d1'], failed: [] }),
    )
    const { handle } = setup([R1])
    await loaded(handle, 2)
    const results: MoveResult[] = await Promise.all([
      handle.move!.mutateAsync({ item: a, at: { local: '2026-12-21T10:00:00', zone: 'UTC' } }),
      handle.move!.mutateAsync({ item: b, at: { local: '2026-12-22T11:00:00', zone: 'UTC' } }),
    ])
    expect(results).toEqual([{ kind: 'started' }, { kind: 'moved', held: 0 }])
  })

  it('moves 15 minutes on the same day by wall-clock time and draws it at the new time while pending', async () => {
    const item = itemFixture({ scheduled_at: '2026-12-20T00:07:33Z', etag: '"v1"' })
    calendarApi([item])
    const gate = deferred()
    const patches = patchApi(async () => {
      await gate.promise
      return HttpResponse.json({ moved: ['d1'], failed: [] })
    })
    const { handle } = setup([R1])
    await loaded(handle)
    const at = dragTarget(item.scheduled_at, 'Asia/Tokyo', { days: 0, milliseconds: 900_000 })
    expect(at).toEqual({ local: '2026-12-20T09:22:33', zone: 'Asia/Tokyo' })
    const move = handle.move!.mutateAsync({ item, at })
    await waitFor(() => {
      expect(patches).toHaveLength(1)
    })
    expect(patches[0]).toEqual({
      id: 'j1',
      ifMatch: '"v1"',
      body: { at: { local: '2026-12-20T09:22:33', zone: 'Asia/Tokyo' } },
    })
    await waitFor(() => {
      expect(handle.pending?.has('j1')).toBe(true)
    })
    const data = cached(handle, R1)!
    expect(data.items[0].scheduled_at).toBe('2026-12-20T00:07:33Z')
    const overlay = applyPending(data.items, handle.pending!, R1.from, R1.to)
    expect(overlay).toHaveLength(1)
    expect(overlay[0]).toMatchObject({
      pending: true,
      item: { job_id: 'j1', scheduled_at: '2026-12-20T00:22:33.000Z' },
    })
    gate.resolve()
    await expect(move).resolves.toEqual({ kind: 'moved', held: 0 })
  })

  it('loads one post once under the calendar key and leaves the composer entry empty', async () => {
    const post = postFixture()
    let gets = 0
    server.use(
      http.get(`${API}/api/v1/posts/:id`, () => {
        gets += 1
        return HttpResponse.json(post)
      }),
    )
    const seen: {
      post?: ReturnType<typeof useCalendarPost>
      missing?: ReturnType<typeof useCalendarPost>
      cached?: ReturnType<typeof usePostCached>
      qc?: QueryClient
    } = {}
    function PostProbe() {
      const postQuery = useCalendarPost(post.id)
      const missingQuery = useCalendarPost(null)
      const cachedQuery = usePostCached(post.id)
      const qc = useQueryClient()
      useEffect(() => {
        Object.assign(seen, { post: postQuery, missing: missingQuery, cached: cachedQuery, qc })
      }, [postQuery, missingQuery, cachedQuery, qc])
      return null
    }
    renderApp(<PostProbe />)
    await waitFor(() => {
      expect(seen.post?.data?.id).toBe(post.id)
    })
    await act(async () => {
      await new Promise((r) => setTimeout(r, 20))
    })
    expect(gets).toBe(1)
    expect(seen.missing?.data).toBeUndefined()
    expect(seen.cached?.data).toBeUndefined()
    expect(seen.qc?.getQueryData(keyFn('posts', post.id))).toBeUndefined()
    expect(seen.qc?.getQueryData(keyFn('publishJobs', 'calendar', 'post', post.id))).toEqual(post)
  })
})
