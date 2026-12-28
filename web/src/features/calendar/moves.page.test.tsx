import { act, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { accountFixture, API, platformFixture, preferencesFixture } from '@/test/fixtures'
import { createTestClock, type TestClock } from '@/test/clock'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { CalendarPage } from './CalendarPage'
import type { CalendarGridProps } from './CalendarGrid'
import { dragTarget, type WallTime } from './moves'
import type { CalendarItem } from './queries'

const NOW = Date.parse('2026-12-20T03:00:00Z')

const gridMock = vi.hoisted(() => ({ latest: null as CalendarGridProps | null }))
vi.mock('./CalendarGrid', () => ({
  CalendarGrid: (props: CalendarGridProps) => {
    gridMock.latest = props
    return null
  },
}))

function itemFixture(over: Partial<CalendarItem> = {}): CalendarItem {
  return {
    kind: 'job',
    job_id: 'j1',
    post_id: 'p1',
    scheduled_at: '2026-12-21T01:00:00Z',
    status: 'scheduled',
    campaign_id: null,
    campaign_color: null,
    text_head: 'Spring sale starts',
    account_ids: ['a1'],
    etag: '"v1"',
    ...over,
  }
}

const problem = (status: number, code: string, extra: Record<string, unknown> = {}) =>
  HttpResponse.json({ code, status, ...extra }, { status, headers: { 'Content-Type': 'application/problem+json' } })

function deferred() {
  let resolve!: () => void
  const promise = new Promise<void>((r) => {
    resolve = r
  })
  return { promise, resolve }
}

interface PatchCall {
  id: string
  ifMatch: string | null
  body: unknown
}

function backend(initial: CalendarItem[]) {
  let items = initial
  let calendarGets = 0
  const patches: PatchCall[] = []
  let answer: (call: PatchCall) => Response | Promise<Response> = () => HttpResponse.json({ moved: ['d1'], failed: [] })
  server.use(
    http.get(`${API}/api/v1/me/preferences`, () => HttpResponse.json(preferencesFixture({ timezone: 'Asia/Tokyo' }))),
    http.get(`${API}/api/v1/calendar`, ({ request }) => {
      calendarGets += 1
      const url = new URL(request.url)
      const from = url.searchParams.get('from') ?? ''
      const to = url.searchParams.get('to') ?? ''
      return HttpResponse.json({
        items: items.filter(
          (i) => Date.parse(i.scheduled_at) >= Date.parse(from) && Date.parse(i.scheduled_at) < Date.parse(to),
        ),
      })
    }),
    http.patch(`${API}/api/v1/publish-jobs/:id`, async ({ request, params }) => {
      const call: PatchCall = {
        id: String(params.id),
        ifMatch: request.headers.get('If-Match'),
        body: await request.json(),
      }
      patches.push(call)
      return answer(call)
    }),
    http.get(`${API}/api/v1/accounts`, () =>
      HttpResponse.json({
        data: [accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' })],
        page: 1,
        page_size: 100,
        total: 1,
      }),
    ),
    http.get(`${API}/api/v1/platforms`, () => HttpResponse.json([platformFixture('p1', 'Chirper')])),
    http.get(`${API}/api/v1/platforms/:id/icon`, () => new HttpResponse(null, { status: 404 })),
    http.get(`${API}/api/v1/campaigns`, () => HttpResponse.json({ data: [], page: 1, page_size: 100, total: 0 })),
  )
  return {
    patches,
    get calendarGets() {
      return calendarGets
    },
    setItems(next: CalendarItem[]) {
      items = next
    },
    onPatch(fn: (call: PatchCall) => Response | Promise<Response>) {
      answer = fn
    },
  }
}

function renderCalendar(route = '/calendar?date=2026-12-20', clock: TestClock = createTestClock(NOW)) {
  return renderApp(<CalendarPage />, { route, clock })
}

async function loaded(count = 1) {
  await waitFor(() => {
    expect(gridMock.latest).not.toBeNull()
    expect(gridMock.latest?.items).toHaveLength(count)
  })
}

function drop(item: CalendarItem, at: WallTime) {
  act(() => {
    gridMock.latest!.onDrop(item, at)
  })
}

const at = (local: string): WallTime => ({ local, zone: 'Asia/Tokyo' })

describe.each(['ltr', 'rtl'] as const)('calendar moves (%s)', (dir) => {
  const originalTz = process.env.TZ
  beforeAll(() => {
    process.env.TZ = 'America/Los_Angeles'
  })
  afterAll(() => {
    process.env.TZ = originalTz
  })
  beforeEach(() => {
    document.documentElement.dir = dir
    gridMock.latest = null
  })
  afterEach(() => {
    document.documentElement.dir = 'ltr'
  })

  it('a moved post sends the wall time with its etag and names the day and time', async () => {
    const item = itemFixture()
    const api = backend([item])
    renderCalendar()
    await loaded()
    drop(item, at('2026-12-22T10:00:00'))
    await waitFor(() => {
      expect(api.patches).toHaveLength(1)
    })
    expect(api.patches[0]).toEqual({
      id: 'j1',
      ifMatch: '"v1"',
      body: { at: { local: '2026-12-22T10:00:00', zone: 'Asia/Tokyo' } },
    })
    expect(await screen.findByText('Moved to Dec 22, 2026, 10:00 AM.')).toBeInTheDocument()
  })

  it('a 15-minute change sends the new time and names the day and the time', async () => {
    const item = itemFixture({ scheduled_at: '2026-12-21T00:07:33Z' })
    const api = backend([item])
    renderCalendar()
    await loaded()
    const moved = dragTarget(item.scheduled_at, 'Asia/Tokyo', { days: 0, milliseconds: 15 * 60_000 })
    expect(moved.local).toBe('2026-12-21T09:22:33')
    drop(item, moved)
    await waitFor(() => {
      expect(api.patches).toHaveLength(1)
    })
    expect(api.patches[0]).toEqual({
      id: 'j1',
      ifMatch: '"v1"',
      body: { at: { local: '2026-12-21T09:22:33', zone: 'Asia/Tokyo' } },
    })
    expect(await screen.findByText('Moved to Dec 21, 2026, 9:22 AM.')).toBeInTheDocument()
  })

  it('held deliveries are reported', async () => {
    const item = itemFixture()
    const api = backend([item])
    api.onPatch(() => HttpResponse.json({ moved: ['d1'], failed: ['d2', 'd3'] }))
    renderCalendar()
    await loaded()
    drop(item, at('2026-12-22T10:00:00'))
    expect(await screen.findByText('Moved to Dec 22, 2026, 10:00 AM.')).toBeInTheDocument()
    expect(await screen.findByText('2 held by the platform kept their old time.')).toBeInTheDocument()
  })

  it('a move every platform refused is held, not moved', async () => {
    const item = itemFixture()
    const api = backend([item])
    api.onPatch(() => HttpResponse.json({ moved: [], failed: ['d1'] }))
    renderCalendar()
    await loaded()
    drop(item, at('2026-12-22T10:00:00'))
    expect(await screen.findByText('1 held by the platform kept their old time.')).toBeInTheDocument()
    expect(screen.queryByText(/^Moved to /)).toBeNull()
  })

  it('409 explains that the post stayed where it was', async () => {
    const item = itemFixture()
    const api = backend([item])
    api.onPatch(() => problem(409, 'not_reschedulable'))
    renderCalendar()
    await loaded()
    drop(item, at('2026-12-22T10:00:00'))
    expect(
      await screen.findByText('This post already started or was canceled, so it stayed where it was.'),
    ).toBeInTheDocument()
  })

  it('412 explains that the post stayed where it was', async () => {
    const item = itemFixture()
    const api = backend([item])
    api.onPatch(() => problem(412, 'version_conflict'))
    renderCalendar()
    await loaded()
    drop(item, at('2026-12-22T10:00:00'))
    expect(
      await screen.findByText('This post changed or started going out in the meantime, so it stayed where it was.'),
    ).toBeInTheDocument()
  })

  it('an ambiguous time opens Move to… on the dropped time', async () => {
    const item = itemFixture()
    const api = backend([item])
    api.onPatch(() =>
      problem(422, 'validation_failed', {
        violations: [
          {
            code: 'schedule_time_ambiguous',
            params: { local: '2026-12-22T10:00:00', earliest_offset: '+09:00', latest_offset: '+10:00' },
          },
        ],
      }),
    )
    renderCalendar()
    await loaded()
    drop(item, at('2026-12-22T10:00:00'))
    const dialog = await screen.findByRole('dialog')
    expect(within(dialog).getByLabelText('Date')).toHaveValue('2026-12-22')
    expect(within(dialog).getByLabelText('Time')).toHaveValue('10:00')
    expect(await within(dialog).findByRole('button', { name: '+09:00' })).toBeInTheDocument()
    expect(within(dialog).getByRole('button', { name: '+10:00' })).toBeInTheDocument()
  })

  it('a nonexistent time opens Move to… on the dropped time', async () => {
    const item = itemFixture()
    const api = backend([item])
    api.onPatch(() =>
      problem(422, 'validation_failed', {
        violations: [
          {
            code: 'schedule_time_nonexistent',
            params: { local: '2026-12-22T10:00:00', zone: 'Asia/Tokyo' },
          },
        ],
      }),
    )
    renderCalendar()
    await loaded()
    drop(item, at('2026-12-22T10:00:00'))
    const dialog = await screen.findByRole('dialog')
    expect(within(dialog).getByLabelText('Date')).toHaveValue('2026-12-22')
    expect(within(dialog).getByLabelText('Time')).toHaveValue('10:00')
    expect(await within(dialog).findByText(/doesn't exist in Asia\/Tokyo/)).toBeInTheDocument()
    expect(within(dialog).queryByRole('button', { name: /^[+-]\d{2}:\d{2}$/ })).toBeNull()
  })

  it('a refusal with violations lists them under the post', async () => {
    const item = itemFixture({ text_head: 'Refused post' })
    const api = backend([item])
    api.onPatch(() =>
      problem(422, 'validation_failed', {
        violations: [{ code: 'schedule_in_past', params: {} }],
      }),
    )
    renderCalendar()
    await loaded()
    drop(item, at('2026-12-22T10:00:00'))
    const line = await screen.findByText("Pick a time that hasn't passed yet.")
    expect(screen.getByText('Refused post').closest('li')).toContainElement(line)
    expect(screen.queryByRole('dialog')).toBeNull()
  })

  it('an offline drop reports the failure and sends nothing more', async () => {
    const item = itemFixture()
    const api = backend([item])
    api.onPatch(() => HttpResponse.error())
    renderCalendar()
    await loaded()
    drop(item, at('2026-12-22T10:00:00'))
    expect(await screen.findByText('Something went wrong. Try again.')).toBeInTheDocument()
    expect(screen.queryByText(/^Moved to /)).toBeNull()
  })

  it('two drops where the first is refused keep both results and name their posts', async () => {
    const first = itemFixture({ job_id: 'j1', text_head: 'First' })
    const second = itemFixture({ job_id: 'j2', scheduled_at: '2026-12-21T02:00:00Z', text_head: 'Second' })
    const api = backend([first, second])
    const gate1 = deferred()
    const gate2 = deferred()
    api.onPatch(async (call) => {
      if (call.id === 'j1') {
        await gate1.promise
        return problem(409, 'not_reschedulable')
      }
      await gate2.promise
      return HttpResponse.json({ moved: ['d1'], failed: [] })
    })
    renderCalendar()
    await loaded(2)
    drop(first, at('2026-12-22T10:00:00'))
    await waitFor(() => {
      expect(api.patches).toHaveLength(1)
    })
    drop(second, at('2026-12-22T11:00:00'))
    await waitFor(() => {
      expect(api.patches).toHaveLength(2)
    })

    gate1.resolve()
    const refused = await screen.findByText('This post already started or was canceled, so it stayed where it was.')
    expect(refused.closest('li')).toHaveTextContent('First')
    gate2.resolve()
    const moved = await screen.findByText('Moved to Dec 22, 2026, 11:00 AM.')
    expect(moved.closest('li')).toHaveTextContent('Second')
    expect(
      screen.getByText('This post already started or was canceled, so it stayed where it was.').closest('li'),
    ).toHaveTextContent('First')
  })

  it('a later drop clears settled results and names the new post', async () => {
    const first = itemFixture({ job_id: 'j1', text_head: 'First' })
    const second = itemFixture({ job_id: 'j2', scheduled_at: '2026-12-21T02:00:00Z', text_head: 'Second' })
    const api = backend([first, second])
    api.onPatch((call) =>
      call.id === 'j1' ? problem(409, 'not_reschedulable') : HttpResponse.json({ moved: ['d1'], failed: [] }),
    )
    renderCalendar()
    await loaded(2)
    drop(first, at('2026-12-22T10:00:00'))
    const refused = await screen.findByText('This post already started or was canceled, so it stayed where it was.')
    expect(refused.closest('li')).toHaveTextContent('First')
    drop(second, at('2026-12-22T11:00:00'))
    const moved = await screen.findByText('Moved to Dec 22, 2026, 11:00 AM.')
    expect(moved.closest('li')).toHaveTextContent('Second')
    expect(screen.queryByText('This post already started or was canceled, so it stayed where it was.')).toBeNull()
  })

  it('going to another period clears the results', async () => {
    const item = itemFixture()
    const api = backend([item])
    api.onPatch(() => problem(409, 'not_reschedulable'))
    renderCalendar()
    await loaded()
    drop(item, at('2026-12-22T10:00:00'))
    await screen.findByText('This post already started or was canceled, so it stayed where it was.')
    const user = userEvent.setup()
    await user.click(screen.getByRole('button', { name: 'Next month' }))
    expect(screen.queryByText('This post already started or was canceled, so it stayed where it was.')).toBeNull()
  })

  it('a drop whose time passed during the drag says so and sends no request', async () => {
    const item = itemFixture({ scheduled_at: '2026-12-21T03:00:30Z' })
    const api = backend([item])
    const clock = createTestClock(NOW)
    renderCalendar('/calendar?date=2026-12-20', clock)
    await loaded()
    // 12:00:00 in Tokyo at NOW; the drop target is 12:00:30, which passes after 45 s.
    act(() => {
      clock.advance(45_000)
    })
    drop(item, at('2026-12-20T12:00:30'))
    expect(
      await screen.findByText('That time has already passed, so this post stayed where it was.'),
    ).toBeInTheDocument()
    expect(api.patches).toHaveLength(0)
  })
})
