import { onlineManager } from '@tanstack/react-query'
import { act, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { useLocation } from 'react-router'
import {
  accountFixture,
  API,
  delegatedWorkspaceFixture,
  ownWorkspaceFixture,
  platformFixture,
  preferencesFixture,
  type Workspace,
} from '@/test/fixtures'
import { createTestClock } from '@/test/clock'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { CalendarPage } from './CalendarPage'
import { dayCollision } from './dnd'
import type { CalendarItem } from './queries'

const OWNER = '0000000a-0000-7000-8000-00000000000a'
const NOW = Date.parse('2026-12-20T03:00:00Z')
const TOMORROW = '2026-12-21'
const DAY_AFTER = '2026-12-22'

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

function backend(initial: CalendarItem[], opts: { timezone?: string; actAs?: string; workspaces?: Workspace[] } = {}) {
  let items = initial
  let calendarGets = 0
  const patches: PatchCall[] = []
  let answer: (call: PatchCall) => Response | Promise<Response> = () => HttpResponse.json({ moved: ['d1'], failed: [] })
  server.use(
    http.get(`${API}/api/v1/me/preferences`, () =>
      HttpResponse.json(preferencesFixture({ timezone: opts.timezone ?? 'Asia/Tokyo' })),
    ),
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

function PathProbe() {
  const location = useLocation()
  return <output data-testid="path">{location.pathname}</output>
}

function renderCalendar(
  route: string,
  clock = createTestClock(NOW),
  opts: { actAs?: string; workspaces?: Workspace[]; probe?: boolean } = {},
) {
  return renderApp(
    opts.probe ? (
      <>
        <CalendarPage />
        <PathProbe />
      </>
    ) : (
      <CalendarPage />
    ),
    {
      route,
      clock,
      actAs: opts.actAs,
      workspaces: opts.workspaces,
    },
  )
}

function stubRect(el: Element, x: number, y: number, width: number, height: number) {
  const rect = {
    x,
    y,
    left: x,
    top: y,
    right: x + width,
    bottom: y + height,
    width,
    height,
    toJSON: () => rect,
  }
  el.getBoundingClientRect = () => rect
}

/** Stubs each day cell as a 100x100 square in a 7-column grid, and each item row inside its cell. */
function layoutGrid(
  container: HTMLElement,
  dir: 'ltr' | 'rtl' = document.documentElement.dir === 'rtl' ? 'rtl' : 'ltr',
) {
  const cells = [...container.querySelectorAll<HTMLElement>('[data-day]')]
  cells.forEach((cell, index) => {
    const col = index % 7
    const row = Math.floor(index / 7)
    const x = (dir === 'rtl' ? 6 - col : col) * 100
    stubRect(cell, x, row * 100, 100, 100)
  })
  for (const row of container.querySelectorAll<HTMLElement>('[data-calendar-item]')) {
    const cell = row.closest<HTMLElement>('[data-day]')
    if (!cell) continue
    const rect = cell.getBoundingClientRect()
    stubRect(row, rect.left + 10, rect.top + 20, 80, 20)
  }
}

/** Gives the drag overlay, which jsdom does not lay out, the rect dnd-kit positions its wrapper at. */
function stubOverlayRect() {
  // eslint-disable-next-line @typescript-eslint/unbound-method -- called with its own element below
  const original = Element.prototype.getBoundingClientRect
  Element.prototype.getBoundingClientRect = function (this: Element) {
    const style = this.matches('[data-drag-overlay]') ? this.parentElement?.style : undefined
    if (!style) return original.call(this)
    const [x, y, width, height] = [style.left, style.top, style.width, style.height].map((v) => parseFloat(v) || 0)
    const rect = { x, y, left: x, top: y, right: x + width, bottom: y + height, width, height, toJSON: () => rect }
    return rect
  }
  return () => {
    Element.prototype.getBoundingClientRect = original
  }
}

async function startDrag(user: ReturnType<typeof userEvent.setup>, text: string) {
  const handle = screen.getByRole('button', { name: `Drag ${text} to another day` })
  act(() => {
    handle.focus()
  })
  await user.keyboard(' ')
  await screen.findByText(`Picked up ${text}.`)
  await act(async () => {
    await new Promise((r) => setTimeout(r, 0))
  })
  return handle
}

function cellOf(text: string): HTMLElement {
  const link = screen.getByRole('link', { name: new RegExp(text) })
  return link.closest<HTMLElement>('[data-day]')!
}

describe('dayCollision', () => {
  const rect = (left: number, top: number, width = 100, height = 100) => ({
    left,
    top,
    right: left + width,
    bottom: top + height,
    width,
    height,
    x: left,
    y: top,
    toJSON: () => ({}),
  })
  const args = (
    pointer: { x: number; y: number } | null,
    collision: ReturnType<typeof rect>,
    days: [string, ReturnType<typeof rect>][],
  ) =>
    ({
      active: { id: 'item', data: { current: {} }, rect: { current: { initial: null, translated: null } } },
      collisionRect: collision,
      droppableRects: new Map(days),
      droppableContainers: days.map(([id]) => ({
        id,
        key: id,
        data: { current: {} },
        disabled: false,
        node: { current: null },
        rect: { current: null },
      })),
      pointerCoordinates: pointer,
    }) as unknown as Parameters<typeof dayCollision>[0]

  it('never picks a neighbor of the pointed day', () => {
    const enabled: [string, ReturnType<typeof rect>][] = [['d2', rect(100, 0)]]
    expect(dayCollision(args({ x: 50, y: 10 }, rect(60, 0, 100, 20), enabled))).toEqual([])
    expect(dayCollision(args({ x: 150, y: 10 }, rect(60, 0, 100, 20), enabled)).map((c) => c.id)).toEqual(['d2'])
  })

  it('uses overlap for the keyboard', () => {
    const days: [string, ReturnType<typeof rect>][] = [
      ['d1', rect(0, 0)],
      ['d2', rect(100, 0)],
    ]
    expect(dayCollision(args(null, rect(20, 0, 120, 20), days))[0]?.id).toBe('d1')
  })
})

describe.each(['ltr', 'rtl'] as const)('calendar drag (%s)', (dir) => {
  const originalTz = process.env.TZ
  beforeAll(() => {
    process.env.TZ = 'America/Los_Angeles'
  })
  afterAll(() => {
    process.env.TZ = originalTz
  })
  let restoreRect: () => void = () => undefined
  beforeEach(() => {
    document.documentElement.dir = dir
    restoreRect = stubOverlayRect()
    ;(Element.prototype as unknown as { scrollIntoView?: () => void }).scrollIntoView = () => undefined
    ;(Element.prototype as unknown as { scrollTo?: () => void }).scrollTo = () => undefined
    ;(Element.prototype as unknown as { scrollBy?: () => void }).scrollBy = () => undefined
  })
  afterEach(() => {
    document.documentElement.dir = 'ltr'
    restoreRect()
    onlineManager.setOnline(true)
  })

  const forward = dir === 'rtl' ? '{ArrowLeft}' : '{ArrowRight}'

  it('dragging a scheduled item a day moves it and says so', async () => {
    const item = itemFixture()
    const api = backend([item])
    const gate = deferred()
    api.onPatch(async () => {
      await gate.promise
      return HttpResponse.json({ moved: ['d1'], failed: [] })
    })
    const { container } = renderCalendar('/calendar')
    await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'Spring sale starts')
    await user.keyboard(forward)
    await user.keyboard(' ')

    await waitFor(() => {
      expect(api.patches).toHaveLength(1)
    })
    expect(api.patches[0]).toEqual({
      id: 'j1',
      ifMatch: '"v1"',
      body: { at: { local: '2026-12-22T10:00:00', zone: 'Asia/Tokyo' } },
    })
    await waitFor(() => {
      expect(cellOf('Spring sale starts')).toHaveAttribute('data-day', DAY_AFTER)
    })
    gate.resolve()
    expect(await screen.findByText(/^Moved to /)).toBeInTheDocument()
  })

  it('tab cancels a drag', async () => {
    const api = backend([itemFixture()])
    const { container } = renderCalendar('/calendar')
    await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'Spring sale starts')
    await user.keyboard(forward)
    await user.keyboard('{Tab}')
    expect(await screen.findByText('Move canceled.')).toBeInTheDocument()
    expect(api.patches).toHaveLength(0)
  })

  it('retrying Move to\u2026 after a 412 sends the refreshed tag', async () => {
    const item = itemFixture()
    const api = backend([item])
    api.onPatch(() => {
      if (api.patches.length === 1) {
        api.setItems([{ ...item, etag: '"v2"' }])
        return problem(412, 'version_conflict')
      }
      return HttpResponse.json({ moved: ['d1'], failed: [] })
    })
    renderCalendar('/calendar')
    const user = userEvent.setup()
    await user.click(await screen.findByRole('button', { name: 'Actions for Spring sale starts' }))
    await user.click(await screen.findByRole('menuitem', { name: 'Move to\u2026' }))
    const dialog = await screen.findByRole('dialog')
    await user.type(within(dialog).getByLabelText('Date'), '2026-12-23')
    await user.type(within(dialog).getByLabelText('Time'), '10:00')
    await user.click(within(dialog).getByRole('button', { name: 'Move it' }))
    await waitFor(() => {
      expect(api.patches).toHaveLength(1)
    })
    expect(api.patches[0].ifMatch).toBe('"v1"')
    expect(await screen.findByText('Someone else changed this. Reload and try again.')).toBeInTheDocument()
    await waitFor(() => {
      expect(api.calendarGets).toBeGreaterThanOrEqual(2)
    })
    await waitFor(() => {
      expect(within(dialog).getByRole('button', { name: 'Move it' })).toBeEnabled()
    })
    await user.click(within(dialog).getByRole('button', { name: 'Move it' }))
    await waitFor(() => {
      expect(api.patches).toHaveLength(2)
    })
    expect(api.patches[1].ifMatch).toBe('"v2"')
  })

  it('a change by someone else while Move to\u2026 is open is refused, not overwritten', async () => {
    const item = itemFixture()
    const api = backend([item])
    api.onPatch(({ ifMatch }) =>
      ifMatch === '"v2"' ? HttpResponse.json({ moved: ['d1'], failed: [] }) : problem(412, 'version_conflict'),
    )
    const clock = createTestClock(NOW)
    renderCalendar('/calendar', clock)
    const user = userEvent.setup()
    await user.click(await screen.findByRole('button', { name: 'Actions for Spring sale starts' }))
    await user.click(await screen.findByRole('menuitem', { name: 'Move to\u2026' }))
    const dialog = await screen.findByRole('dialog')
    await user.type(within(dialog).getByLabelText('Date'), '2026-12-23')
    await user.type(within(dialog).getByLabelText('Time'), '10:00')

    api.setItems([{ ...item, scheduled_at: '2026-12-22T05:00:00Z', etag: '"v2"' }])
    act(() => {
      clock.advance(60_000)
    })
    // The refresh has landed: the dialog names the new time.
    expect(await within(dialog).findByText(/Dec 22, 2026/)).toBeInTheDocument()
    await user.click(within(dialog).getByRole('button', { name: 'Move it' }))
    expect(await screen.findByText('Someone else changed this. Reload and try again.')).toBeInTheDocument()
    expect(api.patches.map((p) => p.ifMatch)).toEqual(['"v1"'])

    await user.click(within(dialog).getByRole('button', { name: 'Move it' }))
    await waitFor(() => {
      expect(api.patches.map((p) => p.ifMatch)).toEqual(['"v1"', '"v2"'])
    })
  })

  it('Move to\u2026 stays open until the answer lands, so a refusal is seen', async () => {
    const api = backend([itemFixture()])
    const gate = deferred()
    api.onPatch(async () => {
      await gate.promise
      return problem(409, 'not_reschedulable')
    })
    renderCalendar('/calendar')
    const user = userEvent.setup()
    await user.click(await screen.findByRole('button', { name: 'Actions for Spring sale starts' }))
    await user.click(await screen.findByRole('menuitem', { name: 'Move to\u2026' }))
    const dialog = await screen.findByRole('dialog')
    await user.type(within(dialog).getByLabelText('Date'), '2026-12-23')
    await user.type(within(dialog).getByLabelText('Time'), '10:00')
    await user.click(within(dialog).getByRole('button', { name: 'Move it' }))
    await waitFor(() => {
      expect(api.patches).toHaveLength(1)
    })
    expect(within(dialog).getByRole('button', { name: 'Cancel' })).toBeDisabled()
    await user.keyboard('{Escape}')
    expect(screen.getByRole('dialog')).toBeInTheDocument()

    gate.resolve()
    await waitFor(() => {
      expect(within(dialog).getByRole('button', { name: 'Cancel' })).toBeEnabled()
    })
    await user.keyboard('{Escape}')
    await waitFor(() => {
      expect(screen.queryByRole('dialog')).toBeNull()
    })
  })

  it.each([
    ['moved', DAY_AFTER],
    ['refused', TOMORROW],
  ])('focus stays on the dropped item when it is %s', async (outcome, day) => {
    const item = itemFixture()
    const api = backend([item])
    const gate = deferred()
    api.onPatch(async () => {
      await gate.promise
      if (outcome === 'refused') return problem(409, 'not_reschedulable')
      api.setItems([{ ...item, scheduled_at: '2026-12-22T01:00:00Z', etag: '"v2"' }])
      return HttpResponse.json({ moved: ['d1'], failed: [] })
    })
    const { container } = renderCalendar('/calendar')
    await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'Spring sale starts')
    await user.keyboard(forward)
    await user.keyboard(' ')
    const focusedDay = () => {
      expect(document.activeElement).toHaveAttribute('data-drag-handle', 'j1')
      return document.activeElement?.closest('[data-day]')?.getAttribute('data-day')
    }
    await waitFor(() => {
      expect(focusedDay()).toBe(DAY_AFTER)
    })
    expect(document.activeElement).toHaveAttribute('aria-disabled', 'true')

    gate.resolve()
    await screen.findByText(outcome === 'moved' ? /^Moved to / : /^This post already started/)
    await waitFor(() => {
      expect(focusedDay()).toBe(day)
    })
    expect(document.activeElement).toHaveAttribute('aria-disabled', 'false')
  })

  it('arrow down moves a week in the month view', async () => {
    const api = backend([itemFixture()])
    const { container } = renderCalendar('/calendar')
    await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'Spring sale starts')
    await user.keyboard('{ArrowDown}')
    await user.keyboard(' ')
    await waitFor(() => {
      expect(api.patches).toHaveLength(1)
    })
    expect(api.patches[0].body).toEqual({ at: { local: '2026-12-28T10:00:00', zone: 'Asia/Tokyo' } })
  })

  it('enter on the item\u2019s link opens the job and starts no drag', async () => {
    const api = backend([itemFixture()])
    const { container } = renderCalendar('/calendar', createTestClock(NOW), { probe: true })
    const link = await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    act(() => {
      link.focus()
    })
    await user.keyboard('{Enter}')
    await waitFor(() => {
      expect(screen.getByTestId('path')).toHaveTextContent('/publish-jobs/j1')
    })
    expect(api.patches).toHaveLength(0)
    expect(screen.queryByText('Picked up Spring sale starts.')).toBeNull()
  })

  it('two drops at once, where the first is refused', async () => {
    const first = itemFixture({ job_id: 'j1', scheduled_at: '2026-12-21T01:00:00Z', text_head: 'First' })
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
      return HttpResponse.json({ moved: [], failed: [] })
    })
    const { container } = renderCalendar('/calendar')
    await screen.findByRole('link', { name: /First/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'First')
    await user.keyboard(forward)
    await user.keyboard(' ')
    await waitFor(() => {
      expect(api.patches).toHaveLength(1)
    })

    await startDrag(user, 'Second')
    await user.keyboard(forward)
    await user.keyboard(' ')
    await waitFor(() => {
      expect(api.patches).toHaveLength(2)
    })

    gate1.resolve()
    expect(
      await screen.findByText('This post already started or was canceled, so it stayed where it was.'),
    ).toBeInTheDocument()
    await waitFor(() => {
      expect(cellOf('Second')).toHaveAttribute('data-day', DAY_AFTER)
    })
    gate2.resolve()
    expect(await screen.findByText(/^Moved to /)).toBeInTheDocument()
  })

  it('409 rolls back and explains', async () => {
    const api = backend([itemFixture()])
    api.onPatch(() => problem(409, 'not_reschedulable'))
    const { container } = renderCalendar('/calendar')
    await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'Spring sale starts')
    await user.keyboard(forward)
    await user.keyboard(' ')
    expect(
      await screen.findByText('This post already started or was canceled, so it stayed where it was.'),
    ).toBeInTheDocument()
    await waitFor(() => {
      expect(cellOf('Spring sale starts')).toHaveAttribute('data-day', TOMORROW)
    })
  })

  it('412 rolls back and explains', async () => {
    const api = backend([itemFixture()])
    api.onPatch(() => problem(412, 'version_conflict'))
    const { container } = renderCalendar('/calendar')
    await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'Spring sale starts')
    await user.keyboard(forward)
    await user.keyboard(' ')
    expect(
      await screen.findByText('This post changed or started going out in the meantime, so it stayed where it was.'),
    ).toBeInTheDocument()
    await waitFor(() => {
      expect(cellOf('Spring sale starts')).toHaveAttribute('data-day', TOMORROW)
    })
  })

  it('an ambiguous time opens Move to\u2026 on that day', async () => {
    const api = backend([itemFixture()])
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
    const { container } = renderCalendar('/calendar')
    await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'Spring sale starts')
    await user.keyboard(forward)
    await user.keyboard(' ')

    const dialog = await screen.findByRole('dialog')
    expect(within(dialog).getByLabelText('Date')).toHaveValue('2026-12-22')
    expect(within(dialog).getByLabelText('Time')).toHaveValue('10:00')
    expect(await within(dialog).findByRole('button', { name: '+09:00' })).toBeInTheDocument()
    expect(within(dialog).getByRole('button', { name: '+10:00' })).toBeInTheDocument()
  })

  it('a nonexistent time opens Move to\u2026 on that day', async () => {
    const api = backend([itemFixture()])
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
    const { container } = renderCalendar('/calendar')
    await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'Spring sale starts')
    await user.keyboard(forward)
    await user.keyboard(' ')

    const dialog = await screen.findByRole('dialog')
    expect(within(dialog).getByLabelText('Date')).toHaveValue('2026-12-22')
    expect(await within(dialog).findByText(/doesn't exist in Asia\/Tokyo/)).toBeInTheDocument()
    expect(within(dialog).queryByRole('button', { name: /^[+-]\d{2}:\d{2}$/ })).toBeNull()
    await waitFor(() => {
      const row = document.querySelector('[data-calendar-item="j1"]')
      expect(row?.closest('[data-day]')).toHaveAttribute('data-day', TOMORROW)
    })
  })

  it('held deliveries are reported', async () => {
    const api = backend([itemFixture()])
    api.onPatch(() => HttpResponse.json({ moved: ['d1'], failed: ['d2', 'd3'] }))
    const { container } = renderCalendar('/calendar')
    await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'Spring sale starts')
    await user.keyboard(forward)
    await user.keyboard(' ')
    expect(await screen.findByText('2 held by the platform kept their old time.')).toBeInTheDocument()
  })

  it('a move the platform refused says only that, returns the item, and the next move sends the new tag', async () => {
    const api = backend([itemFixture()])
    api.onPatch(() => {
      // The server puts the old time back, under a new version.
      api.setItems([itemFixture({ etag: '"v9"' })])
      return HttpResponse.json({ moved: [], failed: ['d1'] })
    })
    const { container } = renderCalendar('/calendar')
    await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const day = () =>
      document.querySelector('[data-calendar-item="j1"]')?.closest('[data-day]')?.getAttribute('data-day')
    const home = day()
    const user = userEvent.setup()
    const gets = api.calendarGets
    await startDrag(user, 'Spring sale starts')
    await user.keyboard(forward)
    await user.keyboard(' ')
    expect(await screen.findByText('1 held by the platform kept their old time.')).toBeInTheDocument()
    expect(screen.queryByText(/^Moved to /)).toBeNull()
    await waitFor(() => {
      expect(api.calendarGets).toBeGreaterThan(gets)
      expect(day()).toBe(home)
    })

    api.onPatch(() => HttpResponse.json({ moved: ['d1'], failed: [] }))
    layoutGrid(container)
    await startDrag(user, 'Spring sale starts')
    await user.keyboard(forward)
    await user.keyboard(' ')
    await screen.findByText(/^Moved to /)
    expect(api.patches[1]?.ifMatch).toBe('"v9"')
  })

  it('past days are not drop targets', async () => {
    const api = backend([itemFixture({ scheduled_at: '2026-12-20T05:00:00Z' })])
    const { container } = renderCalendar('/calendar')
    await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'Spring sale starts')
    await user.keyboard(dir === 'rtl' ? '{ArrowRight}' : '{ArrowLeft}')
    await user.keyboard(' ')
    await act(async () => {
      await new Promise((r) => setTimeout(r, 0))
    })
    expect(api.patches).toHaveLength(0)
  })

  it('today is not a target once the item\u2019s time has passed there', async () => {
    const lateToday = Date.parse('2026-12-20T12:00:00Z')
    const api = backend([itemFixture({ scheduled_at: '2026-12-21T01:00:00Z' })])
    const { container } = renderCalendar('/calendar', createTestClock(lateToday))
    await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'Spring sale starts')
    await user.keyboard(dir === 'rtl' ? '{ArrowRight}' : '{ArrowLeft}')
    await user.keyboard(' ')
    await act(async () => {
      await new Promise((r) => setTimeout(r, 0))
    })
    expect(api.patches).toHaveLength(0)
  })

  it('arrow up and down do nothing in the week view', async () => {
    const api = backend([itemFixture()])
    const { container } = renderCalendar('/calendar?view=week&date=2026-12-21')
    await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'Spring sale starts')
    await user.keyboard('{ArrowDown}')
    await user.keyboard(' ')
    await act(async () => {
      await new Promise((r) => setTimeout(r, 0))
    })
    expect(api.patches).toHaveLength(0)
  })

  it('a view delegate gets no drag handle and no Move to\u2026', async () => {
    backend([itemFixture()])
    renderCalendar('/calendar', createTestClock(NOW), {
      actAs: OWNER,
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture(OWNER, { level: 'view' })],
    })
    await screen.findByRole('link', { name: /Spring sale starts/ })
    expect(screen.queryByRole('button', { name: /^Drag/ })).toBeNull()
    expect(screen.queryByRole('button', { name: /^Actions for/ })).toBeNull()
  })

  it('a limited publish delegate gets no drag handle and no Move to\u2026', async () => {
    backend([itemFixture()])
    renderCalendar('/calendar', createTestClock(NOW), {
      actAs: OWNER,
      workspaces: [
        ownWorkspaceFixture(),
        delegatedWorkspaceFixture(OWNER, { level: 'publish', all_accounts: false, account_ids: ['a1'] }),
      ],
    })
    await screen.findByRole('link', { name: /Spring sale starts/ })
    expect(screen.queryByRole('button', { name: /^Drag/ })).toBeNull()
    expect(screen.queryByRole('button', { name: /^Actions for/ })).toBeNull()
  })

  it('the agenda has Move to\u2026 but no drag handle', async () => {
    backend([itemFixture({ scheduled_at: '2026-12-20T01:00:00Z' })])
    renderCalendar('/calendar?view=agenda&date=2026-12-20')
    await screen.findByRole('link', { name: /Spring sale starts/ })
    expect(screen.getByRole('button', { name: 'Actions for Spring sale starts' })).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: /^Drag/ })).toBeNull()
  })

  it('finished items are not draggable', async () => {
    backend([itemFixture({ status: 'published', scheduled_at: '2026-12-20T01:00:00Z' })])
    renderCalendar('/calendar')
    await screen.findByRole('link', { name: /Spring sale starts/ })
    expect(screen.queryByRole('button', { name: /^Drag/ })).toBeNull()
    expect(screen.queryByRole('button', { name: /^Actions for/ })).toBeNull()
  })

  it('Move to\u2026 from an item menu opens the dialog for that job', async () => {
    backend([itemFixture()])
    renderCalendar('/calendar')
    const user = userEvent.setup()
    await user.click(await screen.findByRole('button', { name: 'Actions for Spring sale starts' }))
    await user.click(await screen.findByRole('menuitem', { name: 'Move to\u2026' }))
    const dialog = await screen.findByRole('dialog')
    expect(within(dialog).getByText('Change when this goes out')).toBeInTheDocument()
  })

  it('the dragged post is drawn outside the grid, so it cannot widen it', async () => {
    backend([itemFixture()])
    const { container } = renderCalendar('/calendar')
    const link = await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'Spring sale starts')
    await user.keyboard(forward)
    const overlay = document.querySelector('[data-drag-overlay]')
    expect(overlay).toHaveTextContent('Spring sale starts')
    expect(overlay?.closest('.overflow-x-auto')).toBeNull()
    expect(link.closest<HTMLElement>('[data-calendar-item]')?.style.transform).toBe('')
    // One link and one handle: the copy that follows the pointer is not a second post.
    expect(screen.getAllByRole('link', { name: /Spring sale starts/ })).toHaveLength(1)
    await user.keyboard('{Escape}')
    await waitFor(() => {
      expect(document.querySelector('[data-drag-overlay]')).toBeNull()
    })
  })

  it('Move to\u2026 while offline fails at once and can be closed', async () => {
    const api = backend([itemFixture()])
    api.onPatch(() => HttpResponse.error())
    renderCalendar('/calendar')
    const user = userEvent.setup()
    await user.click(await screen.findByRole('button', { name: 'Actions for Spring sale starts' }))
    await user.click(await screen.findByRole('menuitem', { name: 'Move to\u2026' }))
    const dialog = await screen.findByRole('dialog')
    await user.type(within(dialog).getByLabelText('Date'), '2026-12-23')
    await user.type(within(dialog).getByLabelText('Time'), '10:00')
    act(() => {
      onlineManager.setOnline(false)
    })
    await user.click(within(dialog).getByRole('button', { name: 'Move it' }))
    expect(await within(dialog).findByRole('alert')).toBeInTheDocument()
    expect(within(dialog).getByRole('button', { name: 'Cancel' })).toBeEnabled()
    await user.keyboard('{Escape}')
    await waitFor(() => {
      expect(screen.queryByRole('dialog')).toBeNull()
    })
    // Nothing waits for the network to come back.
    const sent = api.patches.length
    act(() => {
      onlineManager.setOnline(true)
    })
    await act(async () => {
      await new Promise((r) => setTimeout(r, 50))
    })
    expect(api.patches).toHaveLength(sent)
  })

  it('a drop whose time passed during the drag says so', async () => {
    // 12:00:30 in Tokyo, 30 s after the clock's start.
    const api = backend([itemFixture({ scheduled_at: '2026-12-21T03:00:30Z' })])
    const clock = createTestClock(NOW)
    const { container } = renderCalendar('/calendar', clock)
    await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'Spring sale starts')
    await user.keyboard(dir === 'rtl' ? '{ArrowRight}' : '{ArrowLeft}')
    // Under the 60 s tick, so today's cell still accepts the drop.
    act(() => {
      clock.advance(45_000)
    })
    await user.keyboard(' ')
    expect(await screen.findByText(/^That time has already passed/)).toBeInTheDocument()
    expect(api.patches).toHaveLength(0)
  })

  it.each([
    ['starts publishing', { status: 'publishing' as const }],
    ['is moved by someone else', { scheduled_at: '2026-12-24T01:00:00Z' }],
  ])('a drop of a post that %s during the drag says so', async (_what, change) => {
    const item = itemFixture()
    const api = backend([item])
    api.onPatch(() => problem(412, 'version_conflict'))
    const clock = createTestClock(NOW)
    const { container } = renderCalendar('/calendar', clock)
    await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'Spring sale starts')
    await user.keyboard(forward)
    api.setItems([{ ...item, ...change, etag: '"v2"' }])
    const gets = api.calendarGets
    act(() => {
      clock.advance(60_000)
    })
    await waitFor(() => {
      expect(api.calendarGets).toBeGreaterThan(gets)
    })
    await act(async () => {
      await new Promise((r) => setTimeout(r, 20))
    })
    await user.keyboard(' ')
    expect(await screen.findByText(/^This post changed or started going out/)).toBeInTheDocument()
    expect(api.patches.filter((p) => p.ifMatch === '"v2"')).toHaveLength(0)
  })

  it('a result names its post, and a later drop clears settled results', async () => {
    const first = itemFixture({ job_id: 'j1', text_head: 'First' })
    const second = itemFixture({ job_id: 'j2', scheduled_at: '2026-12-21T02:00:00Z', text_head: 'Second' })
    const api = backend([first, second])
    api.onPatch((call) =>
      call.id === 'j1' ? problem(409, 'not_reschedulable') : HttpResponse.json({ moved: ['d1'], failed: [] }),
    )
    const { container } = renderCalendar('/calendar')
    await screen.findByRole('link', { name: /First/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'First')
    await user.keyboard(forward)
    await user.keyboard(' ')
    const refused = await screen.findByText(/^This post already started/)
    expect(refused.closest('li')).toHaveTextContent('First')

    layoutGrid(container)
    await startDrag(user, 'Second')
    await user.keyboard(forward)
    await user.keyboard(' ')
    const moved = await screen.findByText(/^Moved to /)
    expect(moved.closest('li')).toHaveTextContent('Second')
    expect(screen.queryByText(/^This post already started/)).toBeNull()
  })

  it('going to another period clears the results', async () => {
    const api = backend([itemFixture()])
    api.onPatch(() => problem(409, 'not_reschedulable'))
    const { container } = renderCalendar('/calendar')
    await screen.findByRole('link', { name: /Spring sale starts/ })
    layoutGrid(container)
    const user = userEvent.setup()
    await startDrag(user, 'Spring sale starts')
    await user.keyboard(forward)
    await user.keyboard(' ')
    await screen.findByText(/^This post already started/)
    await user.click(screen.getByRole('button', { name: 'Next' }))
    expect(screen.queryByText(/^This post already started/)).toBeNull()
  })
})
