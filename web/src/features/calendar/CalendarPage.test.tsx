import { act, fireEvent, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { useLocation } from 'react-router'
import { useState, type ReactNode } from 'react'
import { useTranslation } from 'react-i18next'
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import {
  accountFixture,
  API,
  delegatedWorkspaceFixture,
  ownWorkspaceFixture,
  platformFixture,
  postFixture,
  preferencesFixture,
  type Preferences,
  type Workspace,
} from '@/test/fixtures'
import { createTestClock } from '@/test/clock'
import { useClock } from '@/lib/clock'
import { dateIn, startOfDay, weekdayOf } from '@/lib/zone'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { CalendarPage } from './CalendarPage'
import type { CalendarGridProps } from './CalendarGrid'
import { slotTime } from './moves'
import { PostBlock } from './PostBlock'
import type { CalendarItem, DayItem } from './queries'
import { rangeOf, viewDays } from './range'

const NOW = Date.parse('2026-12-20T03:00:00Z')
const OWNER = '0000000a-0000-7000-8000-00000000000a'

type GridImpl = (props: CalendarGridProps) => ReactNode
const gridMock = vi.hoisted(() => ({
  impl: null as GridImpl | null,
  latest: null as CalendarGridProps | null,
}))
vi.mock('./CalendarGrid', () => ({
  CalendarGrid: (props: CalendarGridProps) => {
    gridMock.latest = props
    return gridMock.impl ? gridMock.impl(props) : null
  },
}))

function GridStub(props: CalendarGridProps) {
  const { t } = useTranslation('calendar')
  const clock = useClock()
  const [openDay, setOpenDay] = useState<string | null>(null)
  const days = viewDays(props.view, props.date, props.week.firstDay)
  const shownDays =
    props.view === 'workweek' ? days.filter((day) => props.week.workDays.includes(weekdayOf(day))) : days
  const byDay = new Map<string, DayItem[]>()
  for (const entry of props.items) {
    const day = dateIn(Date.parse(entry.item.scheduled_at), props.zone)
    const list = byDay.get(day) ?? []
    list.push(entry)
    byDay.set(day, list)
  }
  const clickDay = (day: string) => {
    if (openDay !== null) setOpenDay(null)
    const local = slotTime(startOfDay(day, props.zone), props.zone, props.view, clock.now())
    if (local !== null) props.onSlot?.(local)
  }
  return (
    <div data-testid="calendar-grid-stub" data-view={props.view} data-zone={props.zone}>
      {shownDays.map((day) => {
        const dayItems = byDay.get(day) ?? []
        const limit = props.view === 'agenda' ? dayItems.length : 3
        const shown = dayItems.slice(0, limit)
        return (
          <div
            key={day}
            data-date={day}
            data-day={day}
            onClick={() => {
              clickDay(day)
            }}
          >
            {shown.map((entry) => (
              <div
                key={entry.item.job_id}
                data-job-id={entry.item.job_id}
                tabIndex={0}
                onClick={(event) => {
                  event.stopPropagation()
                  props.onOpen(entry.item, event.currentTarget)
                }}
                onKeyDown={(event) => {
                  if (event.key === 'Enter') {
                    event.preventDefault()
                    props.onOpen(entry.item, event.currentTarget)
                  } else if (event.key === 'ContextMenu' || (event.key === 'F10' && event.shiftKey)) {
                    event.preventDefault()
                    props.onMenu(entry.item, { x: 0, y: 0 }, event.currentTarget)
                  }
                }}
                onContextMenu={(event) => {
                  event.preventDefault()
                  event.stopPropagation()
                  props.onMenu(entry.item, { x: event.clientX, y: event.clientY }, event.currentTarget)
                }}
              >
                <PostBlock entry={entry} zone={props.zone} />
              </div>
            ))}
            {props.view !== 'agenda' && dayItems.length > limit && (
              <button
                type="button"
                onClick={(event) => {
                  event.stopPropagation()
                  setOpenDay(openDay === day ? null : day)
                }}
              >
                {t('more', { count: dayItems.length - limit })}
              </button>
            )}
          </div>
        )
      })}
      {openDay !== null && (
        <div className="postit-calendar-popover" role="dialog" aria-label="Posts on this day">
          {(byDay.get(openDay) ?? []).map((entry) => (
            <span key={entry.item.job_id}>{entry.item.text_head}</span>
          ))}
        </div>
      )}
    </div>
  )
}
gridMock.impl = GridStub

function itemFixture(over: Partial<CalendarItem> = {}): CalendarItem {
  return {
    kind: 'job',
    job_id: 'j1',
    post_id: 'p1',
    scheduled_at: '2026-12-20T01:00:00Z',
    status: 'scheduled',
    campaign_id: null,
    campaign_color: null,
    text_head: 'Spring sale starts',
    account_ids: ['a1'],
    etag: '"v1"',
    ...over,
  }
}

const SPRING = {
  id: 'c1',
  name: 'Spring',
  archived: false,
  color: '#0091FF',
  created_at: '2026-01-01T00:00:00Z',
  updated_at: '2026-01-01T00:00:00Z',
}

interface BackendOptions {
  timezone?: string | null
  prefs?: Partial<Preferences>
}

function mockBackend(items: CalendarItem[], opts: BackendOptions = {}) {
  const calls: { from: string; to: string }[] = []
  let current = items
  server.use(
    http.get(`${API}/api/v1/me/preferences`, () =>
      HttpResponse.json(
        preferencesFixture({
          timezone: opts.timezone === undefined ? 'Asia/Tokyo' : opts.timezone,
          ...opts.prefs,
        }),
      ),
    ),
    http.get(`${API}/api/v1/calendar`, ({ request }) => {
      const url = new URL(request.url)
      const from = url.searchParams.get('from') ?? ''
      const to = url.searchParams.get('to') ?? ''
      calls.push({ from, to })
      return HttpResponse.json({
        items: current.filter(
          (i) => Date.parse(i.scheduled_at) >= Date.parse(from) && Date.parse(i.scheduled_at) < Date.parse(to),
        ),
      })
    }),
    http.get(`${API}/api/v1/posts/:id`, ({ params }) =>
      HttpResponse.json(postFixture({ id: String(params.id), text: 'Full post text' })),
    ),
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
    http.get(`${API}/api/v1/campaigns`, () => HttpResponse.json({ data: [SPRING], page: 1, page_size: 100, total: 1 })),
  )
  return {
    calls,
    setItems(next: CalendarItem[]) {
      current = next
    },
  }
}

function LocationProbe() {
  const location = useLocation()
  return <output data-testid="location">{`${location.pathname}${location.search}`}</output>
}

interface RenderOptions {
  clock?: ReturnType<typeof createTestClock>
  actAs?: string
  workspaces?: Workspace[]
}

function renderCalendar(route = '/calendar', opts: RenderOptions = {}) {
  return renderApp(
    <>
      <CalendarPage />
      <LocationProbe />
    </>,
    {
      route,
      clock: opts.clock ?? createTestClock(NOW),
      actAs: opts.actAs,
      workspaces: opts.workspaces,
    },
  )
}

function locationText(): string {
  return screen.getByTestId('location').textContent
}

function searchParams(): URLSearchParams {
  return new URL(locationText(), 'https://test').searchParams
}

function shownDay(jobId: string): string | null {
  return document.querySelector(`[data-job-id="${jobId}"]`)?.closest('[data-date]')?.getAttribute('data-date') ?? null
}

function clickSlot(cell: HTMLElement) {
  fireEvent.pointerDown(cell, { bubbles: true, cancelable: true, button: 0, pointerType: 'mouse' })
  fireEvent.click(cell, { bubbles: true, cancelable: true })
}

function openContextMenu(block: HTMLElement) {
  fireEvent.contextMenu(block, { bubbles: true, cancelable: true, clientX: 10, clientY: 10 })
}

const originalMatchMedia = Object.getOwnPropertyDescriptor(window, 'matchMedia')

function stubWide(wide: boolean) {
  Object.defineProperty(window, 'matchMedia', {
    configurable: true,
    value: (query: string) => ({
      matches: query.includes('960px') ? wide : false,
      media: query,
      onchange: null,
      addListener: () => undefined,
      removeListener: () => undefined,
      addEventListener: () => undefined,
      removeEventListener: () => undefined,
      dispatchEvent: () => false,
    }),
  })
}

describe.each(['ltr', 'rtl'] as const)('CalendarPage (%s)', (dir) => {
  const originalTz = process.env.TZ
  beforeAll(() => {
    process.env.TZ = 'America/Los_Angeles'
  })
  afterAll(() => {
    process.env.TZ = originalTz
  })
  beforeEach(() => {
    document.documentElement.dir = dir
  })
  afterEach(() => {
    document.documentElement.dir = 'ltr'
    if (originalMatchMedia) Object.defineProperty(window, 'matchMedia', originalMatchMedia)
    else Reflect.deleteProperty(window, 'matchMedia')
    localStorage.removeItem('postit.calendarView')
  })

  it('month view asks for the 6-week grid and places a 23:30 Tokyo job on its Tokyo day', async () => {
    const cal = mockBackend([itemFixture({ scheduled_at: '2026-12-20T14:30:00Z' })])
    renderCalendar()
    await waitFor(() => {
      expect(cal.calls).toHaveLength(1)
    })
    expect(cal.calls[0]).toEqual({
      from: '2026-11-28T15:00:00.000Z',
      to: '2027-01-09T15:00:00.000Z',
    })
    expect(document.querySelectorAll('[data-date]')).toHaveLength(42)
    expect(shownDay('j1')).toBe('2026-12-20')
  })

  it('campaign filter narrows items', async () => {
    mockBackend([
      itemFixture({ job_id: 'j1', campaign_id: 'c1', campaign_color: '#0091FF', text_head: 'In campaign' }),
      itemFixture({ job_id: 'j2', campaign_id: null, text_head: 'No campaign' }),
    ])
    renderCalendar()
    await waitFor(() => {
      expect(document.querySelector('[data-job-id="j1"]')).not.toBeNull()
    })
    const user = userEvent.setup()
    await user.click(screen.getByRole('combobox', { name: 'All campaigns' }))
    await user.click(await screen.findByRole('option', { name: 'No campaign' }))
    await waitFor(() => {
      expect(document.querySelector('[data-job-id="j1"]')).toBeNull()
    })
    expect(document.querySelector('[data-job-id="j2"]')).not.toBeNull()
  })

  it('a crowded day shows three and "+N more"', async () => {
    const items = [1, 2, 3, 4, 5].map((n) =>
      itemFixture({
        job_id: `j${String(n)}`,
        scheduled_at: `2026-12-20T0${String(n)}:00:00Z`,
        text_head: `Job ${String(n)}`,
      }),
    )
    mockBackend(items)
    renderCalendar()
    await waitFor(() => {
      expect(document.querySelectorAll('[data-job-id]')).toHaveLength(3)
    })
    const user = userEvent.setup()
    await user.click(screen.getByRole('button', { name: '+2 more' }))
    const popover = await screen.findByRole('dialog', { name: 'Posts on this day' })
    expect(popover).toHaveClass('postit-calendar-popover')
    for (const n of [1, 2, 3, 4, 5]) {
      expect(within(popover).getByText(`Job ${String(n)}`)).toBeInTheDocument()
    }
  })

  it("today goes back to today's month", async () => {
    mockBackend([itemFixture({ scheduled_at: '2027-03-02T01:00:00Z' })])
    renderCalendar('/calendar?date=2027-03-01')
    await waitFor(() => {
      expect(document.querySelector('[data-job-id="j1"]')).not.toBeNull()
    })
    const user = userEvent.setup()
    await user.click(screen.getByRole('button', { name: 'Today' }))
    await waitFor(() => {
      expect(searchParams().get('date')).toBe('2026-12-20')
    })
    expect(screen.getByRole('heading', { level: 2 })).toHaveTextContent('December 2026')
  })

  it('the title names the period and the arrows follow the view', async () => {
    mockBackend([itemFixture()])
    const first = renderCalendar('/calendar')
    expect(await screen.findByRole('heading', { level: 2 })).toHaveTextContent('December 2026')
    const user = userEvent.setup()
    await user.click(screen.getByRole('button', { name: 'Next month' }))
    await waitFor(() => {
      expect(screen.getByRole('heading', { level: 2 })).toHaveTextContent('January 2027')
    })
    expect(searchParams().get('date')).toBe('2027-01-01')
    first.unmount()

    renderCalendar('/calendar?view=week&date=2026-12-20')
    await screen.findByRole('heading', { level: 2 })
    const user2 = userEvent.setup()
    await user2.click(screen.getByRole('button', { name: 'Previous week' }))
    await waitFor(() => {
      expect(searchParams().get('date')).toBe('2026-12-13')
    })
  })

  it('starts the week on the saved first day', async () => {
    const cal = mockBackend([], { prefs: { week_starts_on: 'monday' } })
    renderCalendar('/calendar?view=week&date=2026-12-23')
    await waitFor(() => {
      expect(cal.calls).toHaveLength(1)
    })
    expect(cal.calls[0]).toEqual(rangeOf(viewDays('week', '2026-12-23', 1), 'Asia/Tokyo'))
  })

  it('counts the posts on hidden work-week days and opens Week on the same date', async () => {
    mockBackend([
      itemFixture({
        job_id: 'j-sat-visible',
        scheduled_at: '2026-12-26T01:00:00Z',
        text_head: 'Saturday visible',
      }),
      itemFixture({
        job_id: 'j-sat-filtered',
        scheduled_at: '2026-12-26T02:00:00Z',
        campaign_id: 'c1',
        campaign_color: '#0091FF',
        text_head: 'Saturday filtered out',
      }),
    ])
    renderCalendar('/calendar?view=workweek&date=2026-12-23&campaign=none')
    expect(await screen.findByText('1 post is on a day outside your work week.')).toBeInTheDocument()
    const user = userEvent.setup()
    await user.click(screen.getByRole('button', { name: 'Show the full week' }))
    await waitFor(() => {
      expect(searchParams().get('view')).toBe('week')
    })
    expect(searchParams().get('date')).toBe('2026-12-23')
    expect(screen.getByRole('button', { name: 'Week' })).toHaveAttribute('aria-pressed', 'true')
    expect(document.querySelector('[data-job-id="j-sat-visible"]')).not.toBeNull()
    expect(screen.queryByText(/outside your work week/)).toBeNull()
  })

  it('pluralizes the hidden work-week count', async () => {
    mockBackend([
      itemFixture({ job_id: 'a', scheduled_at: '2026-12-26T01:00:00Z', text_head: 'One' }),
      itemFixture({ job_id: 'b', scheduled_at: '2026-12-26T02:00:00Z', text_head: 'Two' }),
    ])
    renderCalendar('/calendar?view=workweek&date=2026-12-23')
    expect(await screen.findByText('2 posts are on days outside your work week.')).toBeInTheDocument()
  })

  it('does not show the empty message while the calendar loads', async () => {
    let release!: (response: Response) => void
    const pending = new Promise<Response>((resolve) => {
      release = resolve
    })
    mockBackend([])
    server.use(http.get(`${API}/api/v1/calendar`, async () => await pending))
    renderCalendar()
    await screen.findByRole('heading', { name: 'Calendar' })
    await act(async () => {
      await Promise.resolve()
    })
    expect(screen.queryByText('Nothing scheduled in these days.')).toBeNull()
    release(HttpResponse.json({ items: [] }))
    expect(await screen.findByText('Nothing scheduled in these days.')).toBeInTheDocument()
  })

  it('shows the empty message as a status line and keeps the empty grid clickable', async () => {
    mockBackend([])
    renderCalendar('/calendar?date=2026-12-20')
    const empty = await screen.findByText('Nothing scheduled in these days.')
    expect(empty).toHaveAttribute('role', 'status')
    const cell = document.querySelector<HTMLElement>('[data-date="2026-12-21"]')
    expect(cell).not.toBeNull()
    clickSlot(cell!)
    await waitFor(() => {
      expect(locationText()).toBe('/compose/new?at=2026-12-21T09:00')
    })
  })

  it('nothing renders until preferences load', async () => {
    let release!: (response: Response) => void
    const pending = new Promise<Response>((resolve) => {
      release = resolve
    })
    const cal = mockBackend([itemFixture()])
    server.use(http.get(`${API}/api/v1/me/preferences`, async () => await pending))
    renderCalendar()
    await act(async () => {
      await Promise.resolve()
    })
    expect(screen.queryByRole('heading', { name: 'Calendar' })).toBeNull()
    expect(document.querySelectorAll('[data-date]')).toHaveLength(0)
    expect(cal.calls).toHaveLength(0)
    release(HttpResponse.json(preferencesFixture({ timezone: 'Asia/Tokyo' })))
    await waitFor(() => {
      expect(document.querySelector('[data-job-id="j1"]')).not.toBeNull()
    })
  })

  it('a preferences failure shows an error with a retry', async () => {
    let fails = true
    mockBackend([itemFixture()])
    server.use(
      http.get(`${API}/api/v1/me/preferences`, () => {
        if (fails) {
          fails = false
          return HttpResponse.json(
            { code: 'internal', status: 500 },
            { status: 500, headers: { 'Content-Type': 'application/problem+json' } },
          )
        }
        return HttpResponse.json(preferencesFixture({ timezone: 'Asia/Tokyo' }))
      }),
    )
    renderCalendar()
    const user = userEvent.setup()
    await user.click(await screen.findByRole('button', { name: 'Try again' }))
    await waitFor(() => {
      expect(document.querySelector('[data-job-id="j1"]')).not.toBeNull()
    })
  })

  it('a calendar failure shows an error with a retry', async () => {
    let fails = true
    mockBackend([])
    server.use(
      http.get(`${API}/api/v1/calendar`, () => {
        if (fails) {
          fails = false
          return HttpResponse.json(
            { code: 'internal', status: 500 },
            { status: 500, headers: { 'Content-Type': 'application/problem+json' } },
          )
        }
        return HttpResponse.json({ items: [itemFixture()] })
      }),
    )
    renderCalendar()
    expect(await screen.findByRole('alert')).toHaveTextContent('Something went wrong on the server.')
    expect(document.querySelectorAll('[data-date]')).toHaveLength(0)
    const user = userEvent.setup()
    await user.click(screen.getByRole('button', { name: 'Try again' }))
    await waitFor(() => {
      expect(document.querySelector('[data-job-id="j1"]')).not.toBeNull()
    })
  })

  it('an impossible date in the link shows today instead', async () => {
    mockBackend([itemFixture()])
    renderCalendar('/calendar?date=2026-99-99')
    expect(await screen.findByRole('heading', { name: 'December 2026' })).toBeInTheDocument()
    await waitFor(() => {
      expect(document.querySelector('[data-job-id="j1"]')).not.toBeNull()
    })
  })

  it('ignores unknown calendar kinds', async () => {
    const occurrence = { ...itemFixture({ job_id: 'o1' }), kind: 'occurrence' } as unknown as CalendarItem
    mockBackend([occurrence, itemFixture()])
    renderCalendar()
    await waitFor(() => {
      expect(document.querySelector('[data-job-id="j1"]')).not.toBeNull()
    })
    expect(document.querySelector('[data-job-id="o1"]')).toBeNull()
  })

  it('the URL wins over a remembered view', async () => {
    localStorage.setItem('postit.calendarView', 'week')
    mockBackend([itemFixture()])
    renderCalendar('/calendar?view=month&date=2026-12-20')
    await waitFor(() => {
      expect(screen.getByTestId('calendar-grid-stub')).toHaveAttribute('data-view', 'month')
    })
    expect(screen.getByRole('button', { name: 'Month' })).toHaveAttribute('aria-pressed', 'true')
  })

  it('uses the remembered view without one', async () => {
    localStorage.setItem('postit.calendarView', 'workweek')
    mockBackend([itemFixture()])
    renderCalendar('/calendar')
    await waitFor(() => {
      expect(screen.getByTestId('calendar-grid-stub')).toHaveAttribute('data-view', 'workweek')
    })
    expect(screen.getByRole('button', { name: 'Work week' })).toHaveAttribute('aria-pressed', 'true')
  })

  it('opens Agenda below 960px whatever was remembered', async () => {
    stubWide(false)
    localStorage.setItem('postit.calendarView', 'week')
    mockBackend([itemFixture()])
    renderCalendar('/calendar')
    await waitFor(() => {
      expect(screen.getByTestId('calendar-grid-stub')).toHaveAttribute('data-view', 'agenda')
    })
    expect(screen.getByRole('button', { name: 'Agenda' })).toHaveAttribute('aria-pressed', 'true')
  })

  it('choosing a view writes view to the URL and remembers it on a wide page', async () => {
    mockBackend([itemFixture()])
    renderCalendar('/calendar?date=2026-12-20')
    await screen.findByTestId('calendar-grid-stub')
    const user = userEvent.setup()
    for (const [label, value] of [
      ['Month', 'month'],
      ['Week', 'week'],
      ['Work week', 'workweek'],
      ['Agenda', 'agenda'],
    ] as const) {
      await user.click(screen.getByRole('button', { name: label }))
      await waitFor(() => {
        expect(searchParams().get('view')).toBe(value)
        expect(screen.getByTestId('calendar-grid-stub')).toHaveAttribute('data-view', value)
      })
      expect(localStorage.getItem('postit.calendarView')).toBe(value)
    }
  })

  it('choosing a view below 960px writes the URL and leaves the remembered one alone', async () => {
    stubWide(false)
    localStorage.setItem('postit.calendarView', 'week')
    mockBackend([itemFixture()])
    renderCalendar('/calendar?date=2026-12-20')
    await screen.findByTestId('calendar-grid-stub')
    const user = userEvent.setup()
    await user.click(screen.getByRole('button', { name: 'Month' }))
    await waitFor(() => {
      expect(searchParams().get('view')).toBe('month')
    })
    expect(screen.getByTestId('calendar-grid-stub')).toHaveAttribute('data-view', 'month')
    expect(localStorage.getItem('postit.calendarView')).toBe('week')
  })

  it('draws Los Angeles days when no zone is saved, and UTC days when UTC is saved', async () => {
    const post = itemFixture({ scheduled_at: '2026-12-20T03:00:00Z', text_head: 'Zone post' })
    const losAngeles = mockBackend([post], { timezone: null })
    const first = renderCalendar('/calendar?date=2026-12-20')
    await waitFor(() => {
      expect(losAngeles.calls).toHaveLength(1)
    })
    expect(screen.getByTestId('calendar-grid-stub')).toHaveAttribute('data-zone', 'America/Los_Angeles')
    expect(shownDay('j1')).toBe('2026-12-19')
    first.unmount()

    const utc = mockBackend([post], { timezone: 'UTC' })
    renderCalendar('/calendar?date=2026-12-20')
    await waitFor(() => {
      expect(utc.calls).toHaveLength(1)
    })
    expect(screen.getByTestId('calendar-grid-stub')).toHaveAttribute('data-zone', 'UTC')
    expect(shownDay('j1')).toBe('2026-12-20')
  })

  it('a click enlarges the post without changing the URL, and Escape returns focus to the block', async () => {
    mockBackend([itemFixture()])
    renderCalendar('/calendar?date=2026-12-20')
    const block = await waitFor(() => {
      const el = document.querySelector<HTMLElement>('[data-job-id="j1"]')
      expect(el).not.toBeNull()
      return el!
    })
    const before = locationText()
    const user = userEvent.setup()
    await user.click(block)
    expect(await screen.findByRole('dialog', { name: 'Post details' })).toBeInTheDocument()
    expect(locationText()).toBe(before)
    await user.keyboard('{Escape}')
    await waitFor(() => {
      expect(screen.queryByRole('dialog', { name: 'Post details' })).toBeNull()
    })
    expect(document.activeElement).toHaveAttribute('data-job-id', 'j1')
  })

  it('with a post enlarged, an empty-slot click closes it and stays; the next click opens the composer', async () => {
    mockBackend([itemFixture()])
    renderCalendar('/calendar?date=2026-12-20')
    const block = await waitFor(() => {
      const el = document.querySelector<HTMLElement>('[data-job-id="j1"]')
      expect(el).not.toBeNull()
      return el!
    })
    const user = userEvent.setup()
    await user.click(block)
    await screen.findByRole('dialog', { name: 'Post details' })
    const before = locationText()
    const cell = document.querySelector<HTMLElement>('[data-date="2026-12-21"]')!
    clickSlot(cell)
    await waitFor(() => {
      expect(screen.queryByRole('dialog', { name: 'Post details' })).toBeNull()
    })
    expect(locationText()).toBe(before)
    clickSlot(cell)
    await waitFor(() => {
      expect(locationText()).toBe('/compose/new?at=2026-12-21T09:00')
    })
  })

  it('with the menu open, an empty-slot click closes it and stays; the next click opens the composer', async () => {
    mockBackend([itemFixture()])
    renderCalendar('/calendar?date=2026-12-20')
    const block = await waitFor(() => {
      const el = document.querySelector<HTMLElement>('[data-job-id="j1"]')
      expect(el).not.toBeNull()
      return el!
    })
    openContextMenu(block)
    await screen.findByRole('menu', { name: 'Post actions' })
    const before = locationText()
    const cell = document.querySelector<HTMLElement>('[data-date="2026-12-21"]')!
    clickSlot(cell)
    await waitFor(() => {
      expect(screen.queryByRole('menu')).toBeNull()
    })
    expect(document.activeElement).toBe(block)
    expect(locationText()).toBe(before)
    clickSlot(cell)
    await waitFor(() => {
      expect(locationText()).toBe('/compose/new?at=2026-12-21T09:00')
    })
  })

  it('returns focus to the block when the menu closes with Escape, including from the keyboard', async () => {
    mockBackend([itemFixture()])
    renderCalendar('/calendar?date=2026-12-20')
    const block = await waitFor(() => {
      const el = document.querySelector<HTMLElement>('[data-job-id="j1"]')
      expect(el).not.toBeNull()
      return el!
    })
    block.focus()
    fireEvent.keyDown(block, { key: 'F10', shiftKey: true, bubbles: true })
    await screen.findByRole('menu', { name: 'Post actions' })
    const user = userEvent.setup()
    await user.keyboard('{Escape}')
    await waitFor(() => {
      expect(screen.queryByRole('menu')).toBeNull()
    })
    expect(document.activeElement).toBe(block)
  })

  it('returns focus to the block when the menu closes with an outside click', async () => {
    mockBackend([itemFixture()])
    renderCalendar('/calendar?date=2026-12-20')
    const block = await waitFor(() => {
      const el = document.querySelector<HTMLElement>('[data-job-id="j1"]')
      expect(el).not.toBeNull()
      return el!
    })
    openContextMenu(block)
    await screen.findByRole('menu', { name: 'Post actions' })
    const heading = document.querySelector('h1')!
    fireEvent.pointerDown(heading, { bubbles: true, cancelable: true })
    await waitFor(() => {
      expect(screen.queryByRole('menu')).toBeNull()
    })
    expect(document.activeElement).toBe(block)
  })

  it('finds the replaced block when the menu closes', async () => {
    mockBackend([itemFixture()])
    renderCalendar('/calendar?date=2026-12-20')
    const block = await waitFor(() => {
      const el = document.querySelector<HTMLElement>('[data-job-id="j1"]')
      expect(el).not.toBeNull()
      return el!
    })
    openContextMenu(block)
    await screen.findByRole('menu', { name: 'Post actions' })
    const replacement = document.createElement('div')
    replacement.dataset.jobId = 'j1'
    replacement.tabIndex = 0
    block.replaceWith(replacement)
    const user = userEvent.setup()
    await user.keyboard('{Escape}')
    await waitFor(() => {
      expect(screen.queryByRole('menu')).toBeNull()
    })
    expect(document.activeElement).toBe(replacement)
  })

  it('opening the menu while a post is enlarged closes the enlarged post', async () => {
    mockBackend([itemFixture()])
    renderCalendar('/calendar?date=2026-12-20')
    const block = await waitFor(() => {
      const el = document.querySelector<HTMLElement>('[data-job-id="j1"]')
      expect(el).not.toBeNull()
      return el!
    })
    await userEvent.setup().click(block)
    expect(await screen.findByRole('dialog', { name: 'Post details' })).toBeInTheDocument()
    openContextMenu(block)
    expect(await screen.findByRole('menu', { name: 'Post actions' })).toBeInTheDocument()
    expect(screen.queryByRole('dialog', { name: 'Post details' })).toBeNull()
  })

  it('takes no space for the second row when it has nothing to show', async () => {
    mockBackend([itemFixture()])
    renderCalendar('/calendar?date=2026-12-20')
    await waitFor(() => {
      expect(document.querySelector('[data-job-id="j1"]')).not.toBeNull()
    })
    const live = screen.getByTestId('calendar-lines')
    expect(live.parentElement).toHaveClass('sr-only')
  })

  it('with "+N more" open, an empty-slot click closes it and stays; the next click opens the composer', async () => {
    const items = [1, 2, 3, 4, 5].map((n) =>
      itemFixture({
        job_id: `j${String(n)}`,
        scheduled_at: `2026-12-20T0${String(n)}:00:00Z`,
        text_head: `Job ${String(n)}`,
      }),
    )
    mockBackend(items)
    renderCalendar('/calendar?date=2026-12-20')
    await waitFor(() => {
      expect(document.querySelectorAll('[data-job-id]')).toHaveLength(3)
    })
    const user = userEvent.setup()
    await user.click(screen.getByRole('button', { name: '+2 more' }))
    await waitFor(() => {
      expect(document.querySelector('.postit-calendar-popover')).not.toBeNull()
    })
    const before = locationText()
    const cell = document.querySelector<HTMLElement>('[data-date="2026-12-22"]')!
    clickSlot(cell)
    await waitFor(() => {
      expect(document.querySelector('.postit-calendar-popover')).toBeNull()
    })
    expect(locationText()).toBe(before)
    clickSlot(cell)
    await waitFor(() => {
      expect(locationText()).toBe('/compose/new?at=2026-12-22T09:00')
    })
  })

  it('keeps an enlarged post open through a refresh, shows the new status, and closes when it leaves the range', async () => {
    const initial = itemFixture()
    const cal = mockBackend([initial])
    const clock = createTestClock(NOW)
    renderCalendar('/calendar?date=2026-12-20', { clock })
    const block = await waitFor(() => {
      const el = document.querySelector<HTMLElement>('[data-job-id="j1"]')
      expect(el).not.toBeNull()
      return el!
    })
    await userEvent.setup().click(block)
    const dialog = await screen.findByRole('dialog', { name: 'Post details' })
    expect(within(dialog).getByText('Scheduled')).toBeInTheDocument()

    cal.setItems([{ ...initial, status: 'publishing', etag: '"v2"' }])
    act(() => {
      clock.advance(60_000)
    })
    await waitFor(() => {
      expect(cal.calls.length).toBeGreaterThanOrEqual(2)
    })
    await waitFor(() => {
      expect(within(screen.getByRole('dialog', { name: 'Post details' })).getByText('Publishing')).toBeInTheDocument()
    })

    cal.setItems([])
    act(() => {
      clock.advance(60_000)
    })
    await waitFor(() => {
      expect(cal.calls.length).toBeGreaterThanOrEqual(3)
    })
    await waitFor(() => {
      expect(screen.queryByRole('dialog', { name: 'Post details' })).toBeNull()
    })
  })

  it('an empty slot opens the composer from Month; a view delegate click does nothing', async () => {
    mockBackend([itemFixture()])
    const owner = renderCalendar('/calendar?date=2026-12-20')
    await screen.findByTestId('calendar-grid-stub')
    clickSlot(document.querySelector<HTMLElement>('[data-date="2026-12-21"]')!)
    await waitFor(() => {
      expect(locationText()).toBe('/compose/new?at=2026-12-21T09:00')
    })
    owner.unmount()

    mockBackend([itemFixture()])
    renderCalendar('/calendar?date=2026-12-20', {
      actAs: OWNER,
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture(OWNER, { level: 'view' })],
    })
    await waitFor(() => {
      expect(screen.getByTestId('calendar-grid-stub')).toBeInTheDocument()
    })
    expect(gridMock.latest?.onSlot).toBeUndefined()
    clickSlot(document.querySelector<HTMLElement>('[data-date="2026-12-21"]')!)
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 20))
    })
    expect(locationText()).toBe('/calendar?date=2026-12-20')
  })

  it('offers Move to… only to the owner and a whole-workspace publish delegate', async () => {
    const cases: {
      name: string
      item?: Partial<CalendarItem>
      actAs?: string
      workspaces?: Workspace[]
      shown: boolean
    }[] = [
      { name: 'owner', shown: true },
      {
        name: 'whole-workspace publish delegate',
        actAs: OWNER,
        workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture(OWNER, { level: 'publish' })],
        shown: true,
      },
      {
        name: 'view delegate',
        actAs: OWNER,
        workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture(OWNER, { level: 'view' })],
        shown: false,
      },
      {
        name: 'limited publish delegate',
        actAs: OWNER,
        workspaces: [
          ownWorkspaceFixture(),
          delegatedWorkspaceFixture(OWNER, { level: 'publish', all_accounts: false, account_ids: ['a1'] }),
        ],
        shown: false,
      },
      { name: 'finished post', item: { status: 'published' }, shown: false },
    ]
    for (const one of cases) {
      mockBackend([itemFixture(one.item)])
      const rendered = renderCalendar('/calendar?date=2026-12-20', {
        actAs: one.actAs,
        workspaces: one.workspaces,
      })
      const block = await waitFor(() => {
        const el = document.querySelector<HTMLElement>('[data-job-id="j1"]')
        expect(el, one.name).not.toBeNull()
        return el!
      })
      openContextMenu(block)
      const menu = await screen.findByRole('menu', { name: 'Post actions' })
      if (one.shown) {
        expect(within(menu).getByRole('menuitem', { name: 'Move to…' }), one.name).toBeInTheDocument()
      } else {
        expect(within(menu).queryByRole('menuitem', { name: 'Move to…' }), one.name).toBeNull()
      }
      rendered.unmount()
    }
  })
})
