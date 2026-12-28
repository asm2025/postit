import { act, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { useSearchParams } from 'react-router'
import { vi } from 'vitest'
import { accountFixture, API, platformFixture, preferencesFixture } from '@/test/fixtures'
import { createTestClock } from '@/test/clock'
import { addDays } from '@/lib/zone'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { CalendarPage } from './CalendarPage'
import type { CalendarItem } from './queries'
import { rangeOf, viewDays } from './range'

const weekStartMock = vi.hoisted(() => ({ value: 0 }))
vi.mock('./range', async (importOriginal) => {
  const actual = await importOriginal<typeof import('./range')>()
  return { ...actual, firstDayOfWeek: () => weekStartMock.value }
})

const NOW = Date.parse('2026-12-20T03:00:00Z')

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

function mockBackend(items: CalendarItem[], opts: { timezone?: string } = {}) {
  const calls: { from: string; to: string }[] = []
  server.use(
    http.get(`${API}/api/v1/me/preferences`, () =>
      HttpResponse.json(preferencesFixture({ timezone: opts.timezone ?? 'Asia/Tokyo' })),
    ),
    http.get(`${API}/api/v1/calendar`, ({ request }) => {
      const url = new URL(request.url)
      const from = url.searchParams.get('from') ?? ''
      const to = url.searchParams.get('to') ?? ''
      calls.push({ from, to })
      return HttpResponse.json({
        items: items.filter(
          (i) => Date.parse(i.scheduled_at) >= Date.parse(from) && Date.parse(i.scheduled_at) < Date.parse(to),
        ),
      })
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
    http.get(`${API}/api/v1/campaigns`, () => HttpResponse.json({ data: [SPRING], page: 1, page_size: 100, total: 1 })),
  )
  return { calls }
}

function LocationProbe() {
  const [params] = useSearchParams()
  return <output data-testid="search">{params.toString()}</output>
}

function renderCalendar(route = '/calendar', probe = false) {
  return renderApp(
    probe ? (
      <>
        <CalendarPage />
        <LocationProbe />
      </>
    ) : (
      <CalendarPage />
    ),
    {
      route,
      clock: createTestClock(NOW),
    },
  )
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
  })

  it('month view places a 23:30 Tokyo job on its Tokyo day', async () => {
    mockBackend([itemFixture({ scheduled_at: '2026-12-20T14:30:00Z' })])
    renderCalendar()
    const link = await screen.findByRole('link', { name: /Spring sale starts/ })
    expect(link.closest('[data-day]')).toHaveAttribute('data-day', '2026-12-20')
  })

  it('month view asks for the 6-week grid', async () => {
    const cal = mockBackend([itemFixture()])
    renderCalendar()
    await waitFor(() => {
      expect(cal.calls).toHaveLength(1)
    })
    expect(cal.calls[0]).toEqual({
      from: '2026-11-28T15:00:00.000Z',
      to: '2027-01-09T15:00:00.000Z',
    })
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
    await screen.findByRole('link', { name: /Job 1/ })
    const cell = document.querySelector<HTMLElement>('[data-day="2026-12-20"]')!
    expect(within(cell).getAllByRole('link')).toHaveLength(3)
    const user = userEvent.setup()
    await user.click(within(cell).getByRole('button', { name: '+2 more' }))

    const popover = await screen.findByRole('dialog')
    expect(within(popover).getAllByRole('link')).toHaveLength(5)
    expect(within(popover).getAllByRole('button', { name: /^Actions for/ })).toHaveLength(5)
    expect(within(popover).queryByRole('button', { name: /^Drag/ })).toBeNull()
  })

  it('week view lists the week in time order', async () => {
    mockBackend([
      itemFixture({ job_id: 'j-late', scheduled_at: '2026-12-20T01:00:00Z', text_head: 'Late' }),
      itemFixture({ job_id: 'j-early', scheduled_at: '2026-12-20T00:00:00Z', text_head: 'Early' }),
    ])
    renderCalendar('/calendar?view=week&date=2026-12-20')
    const early = await screen.findByRole('link', { name: /Early/ })
    const cell = early.closest<HTMLElement>('[data-day]')!
    expect(cell).toHaveAttribute('data-day', '2026-12-20')
    const links = within(cell).getAllByRole('link')
    expect(links.map((l) => (l.textContent.includes('Early') ? 'Early' : 'Late'))).toEqual(['Early', 'Late'])
  })

  it('agenda view shows 30 days and Show more fetches the next 30', async () => {
    const cal = mockBackend([
      itemFixture({ job_id: 'j1', scheduled_at: '2026-12-20T01:00:00Z', text_head: 'First' }),
      itemFixture({ job_id: 'j2', scheduled_at: '2027-01-25T01:00:00Z', text_head: 'Later' }),
    ])
    renderCalendar('/calendar?view=agenda&date=2026-12-20')
    await screen.findByRole('link', { name: /First/ })
    expect(document.querySelectorAll('[data-day]')).toHaveLength(30)
    const chunks = [0, 30].map((offset) => viewDays('agenda', addDays('2026-12-20', offset), 0))
    expect(cal.calls[0]).toEqual(rangeOf(chunks[0], 'Asia/Tokyo'))

    const user = userEvent.setup()
    await user.click(screen.getByRole('button', { name: 'Show more' }))
    await waitFor(() => {
      expect(cal.calls).toHaveLength(2)
    })
    expect(cal.calls[1]).toEqual(rangeOf(chunks[1], 'Asia/Tokyo'))
    expect(await screen.findByRole('link', { name: /Later/ })).toBeInTheDocument()
    expect(document.querySelectorAll('[data-day]')).toHaveLength(60)
  })

  it('campaign filter narrows items', async () => {
    mockBackend([
      itemFixture({ job_id: 'j1', campaign_id: 'c1', campaign_color: '#0091FF', text_head: 'In campaign' }),
      itemFixture({ job_id: 'j2', campaign_id: null, text_head: 'No campaign' }),
    ])
    renderCalendar()
    await screen.findByRole('link', { name: /In campaign/ })
    const user = userEvent.setup()
    await user.click(screen.getByRole('combobox', { name: 'All campaigns' }))
    await user.click(await screen.findByRole('option', { name: 'No campaign' }))
    await waitFor(() => {
      expect(screen.queryByRole('link', { name: /In campaign/ })).toBeNull()
    })
    expect(screen.getByRole('link', { name: /No campaign/ })).toBeInTheDocument()
  })

  it('item links to its job and uses the campaign color', async () => {
    mockBackend([itemFixture({ job_id: 'j1', campaign_id: 'c1', campaign_color: '#0091FF' })])
    renderCalendar()
    const link = await screen.findByRole('link', { name: /Spring sale starts/ })
    expect(link).toHaveAttribute('href', '/publish-jobs/j1')
    expect(link.parentElement?.getAttribute('style') ?? '').toMatch(/#0091FF|rgb\(0, 145, 255\)/)
  })

  it.each(['published', 'partial', 'failed', 'canceled'] as const)(
    'a %s item is muted by its colors, never by fading its text',
    async (status) => {
      mockBackend([itemFixture({ status })])
      renderCalendar()
      const link = await screen.findByRole('link', { name: /Spring sale starts/ })
      const row = link.closest('[data-calendar-item]')
      expect(row).toHaveClass('bg-raised', 'text-muted-foreground')
      expect(row?.className).not.toMatch(/opacity-/)
    },
  )

  it("today goes back to today's month", async () => {
    mockBackend([itemFixture({ scheduled_at: '2027-03-02T01:00:00Z' })])
    renderCalendar('/calendar?date=2027-03-01', true)
    await screen.findByRole('link', { name: /Spring sale starts/ })
    const user = userEvent.setup()
    await user.click(screen.getByRole('button', { name: 'Today' }))
    await waitFor(() => {
      expect(screen.getByTestId('search')).toHaveTextContent('date=2026-12-20')
    })
    expect(screen.getByRole('heading', { level: 2 })).toHaveTextContent('December 2026')
  })

  it('the title names the period', async () => {
    mockBackend([itemFixture()])
    const first = renderCalendar('/calendar', true)
    expect(await screen.findByRole('heading', { level: 2 })).toHaveTextContent('December 2026')
    const user = userEvent.setup()
    await user.click(screen.getByRole('button', { name: 'Next' }))
    await waitFor(() => {
      expect(screen.getByRole('heading', { level: 2 })).toHaveTextContent('January 2027')
    })
    expect(screen.getByTestId('search')).toHaveTextContent('date=2027-01-01')
    first.unmount()

    renderCalendar('/calendar?view=week&date=2026-12-20', true)
    await screen.findByRole('heading', { level: 2 })
    const user2 = userEvent.setup()
    await user2.click(screen.getByRole('button', { name: 'Previous' }))
    await waitFor(() => {
      expect(screen.getByTestId('search')).toHaveTextContent('date=2026-12-13')
    })
  })

  it('week view across a DST change', async () => {
    const cal = mockBackend(
      [
        itemFixture({ job_id: 'j-before', scheduled_at: '2026-03-08T04:30:00Z', text_head: 'Before' }),
        itemFixture({ job_id: 'j-start', scheduled_at: '2026-03-08T05:30:00Z', text_head: 'Start' }),
        itemFixture({ job_id: 'j-end', scheduled_at: '2026-03-15T03:30:00Z', text_head: 'End' }),
      ],
      { timezone: 'America/New_York' },
    )
    renderCalendar('/calendar?view=week&date=2026-03-08')
    const start = await screen.findByRole('link', { name: /Start/ })
    await waitFor(() => {
      expect(cal.calls).toHaveLength(1)
    })
    expect(cal.calls[0]).toEqual({
      from: '2026-03-08T05:00:00.000Z',
      to: '2026-03-15T04:00:00.000Z',
    })
    expect(start.closest('[data-day]')).toHaveAttribute('data-day', '2026-03-08')
    const end = await screen.findByRole('link', { name: /End/ })
    expect(end.closest('[data-day]')).toHaveAttribute('data-day', '2026-03-14')
    expect(screen.queryByRole('link', { name: /Before/ })).toBeNull()
  })

  it('week start follows the locale', async () => {
    weekStartMock.value = 1
    try {
      mockBackend([itemFixture()])
      renderCalendar()
      await screen.findByRole('link', { name: /Spring sale starts/ })
      expect(screen.getByText('Mon')).toBeInTheDocument()
      expect(document.querySelectorAll('[data-day]')[0]).toHaveAttribute('data-day', '2026-11-30')
    } finally {
      weekStartMock.value = 0
    }
  })

  it("the item's link keeps its role", async () => {
    mockBackend([itemFixture({ scheduled_at: '2026-12-20T01:00:00Z', text_head: 'Spring sale starts' })])
    renderCalendar()
    const time = new Intl.DateTimeFormat('en-US', {
      hour: 'numeric',
      minute: '2-digit',
      timeZone: 'Asia/Tokyo',
    }).format(new Date('2026-12-20T01:00:00Z'))
    const link = await screen.findByRole('link', { name: `${time}, Spring sale starts, Scheduled` })
    const actions = screen.getByRole('button', { name: 'Actions for Spring sale starts' })
    expect(link).not.toContainElement(actions)
    expect(link.parentElement).toContainElement(actions)
  })

  it('nothing renders until preferences load', async () => {
    let release!: (r: Response) => void
    const pending = new Promise<Response>((r) => {
      release = r
    })
    const cal = mockBackend([itemFixture()])
    server.use(http.get(`${API}/api/v1/me/preferences`, async () => await pending))
    renderCalendar()
    await act(async () => {
      await Promise.resolve()
    })
    expect(document.querySelectorAll('[data-day]')).toHaveLength(0)
    expect(screen.queryByRole('heading', { name: 'Calendar' })).toBeNull()
    expect(cal.calls).toHaveLength(0)
    release(HttpResponse.json(preferencesFixture({ timezone: 'Asia/Tokyo' })))
    expect(await screen.findByRole('link', { name: /Spring sale starts/ })).toBeInTheDocument()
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
    expect(await screen.findByRole('link', { name: /Spring sale starts/ })).toBeInTheDocument()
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
    expect(document.querySelectorAll('[data-day]')).toHaveLength(0)
    const user = userEvent.setup()
    await user.click(screen.getByRole('button', { name: 'Try again' }))
    expect(await screen.findByRole('link', { name: /Spring sale starts/ })).toBeInTheDocument()
  })

  it('Show more resets when leaving the agenda and coming back', async () => {
    mockBackend([itemFixture({ scheduled_at: '2026-12-20T01:00:00Z' })])
    renderCalendar('/calendar?view=agenda&date=2026-12-20')
    await screen.findByRole('link', { name: /Spring sale starts/ })
    const user = userEvent.setup()
    await user.click(screen.getByRole('button', { name: 'Show more' }))
    await waitFor(() => {
      expect(document.querySelectorAll('[data-day]')).toHaveLength(60)
    })
    await user.click(screen.getByRole('button', { name: 'Month' }))
    await waitFor(() => {
      expect(document.querySelectorAll('[data-day]')).toHaveLength(42)
    })
    await user.click(screen.getByRole('button', { name: 'Agenda' }))
    await waitFor(() => {
      expect(document.querySelectorAll('[data-day]')).toHaveLength(30)
    })
  })

  it('does not show the empty message while the calendar loads', async () => {
    let release!: (r: Response) => void
    const pending = new Promise<Response>((r) => {
      release = r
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

  it('an impossible date in the link shows today instead', async () => {
    mockBackend([itemFixture()])
    renderCalendar('/calendar?date=2026-99-99')
    expect(await screen.findByRole('heading', { name: 'December 2026' })).toBeInTheDocument()
    expect(await screen.findByRole('link', { name: /Spring sale starts/ })).toBeInTheDocument()
  })

  it('month grid uses logical classes only', async () => {
    mockBackend([itemFixture({ campaign_id: 'c1', campaign_color: '#0091FF' })])
    const { container } = renderCalendar()
    await screen.findByRole('link', { name: /Spring sale starts/ })
    for (const el of container.querySelectorAll('[class]')) {
      const className = el.getAttribute('class') ?? ''
      for (const cls of className.split(/\s+/)) {
        expect(cls, cls).not.toMatch(/^(left|right|ml|mr|pl|pr)-/)
        expect(cls, cls).not.toMatch(/^border-[lr](\b|-)/)
      }
    }
  })
})
