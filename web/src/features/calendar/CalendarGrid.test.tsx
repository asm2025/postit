import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { ClockProvider, useNow } from '@/lib/clock'
import { createTestClock } from '@/test/clock'
import type { Week } from '@/features/me/week'
import { CalendarGrid, useOpeningScroll, type CalendarGridProps } from './CalendarGrid'
import type { CalendarItem, DayItem } from './queries'

const NOW = Date.parse('2026-12-20T03:00:00Z')
const WEEK: Week = { firstDay: 0, workDays: [1, 2, 3, 4, 5] }

function itemFixture(over: Partial<CalendarItem> = {}): CalendarItem {
  return {
    kind: 'job',
    job_id: 'j1',
    post_id: 'p1',
    scheduled_at: '2026-12-20T01:00:00Z',
    status: 'scheduled',
    campaign_id: null,
    campaign_color: null,
    text_head: 'Teaser',
    account_ids: ['a1'],
    etag: '"v1"',
    ...over,
  }
}

function entryFixture(over: Partial<CalendarItem> = {}, pending = false): DayItem {
  return { item: itemFixture(over), pending }
}

function renderGrid(over: Partial<CalendarGridProps> = {}) {
  const clock = createTestClock(NOW)
  const props: CalendarGridProps = {
    view: 'month',
    date: '2026-12-20',
    zone: 'Asia/Tokyo',
    localeTag: 'en-US',
    week: WEEK,
    items: [],
    canMove: true,
    onOpen: vi.fn(),
    onMenu: vi.fn(),
    onDrop: vi.fn(),
    onSlot: vi.fn(),
    ...over,
  }
  const utils = render(
    <ClockProvider clock={clock}>
      <CalendarGrid {...props} />
    </ClockProvider>,
  )
  return { ...utils, props, clock }
}

function shownDates(container: HTMLElement): string[] {
  const dates = [...container.querySelectorAll<HTMLElement>('[data-date]')].map((el) => el.dataset.date ?? '')
  return [...new Set(dates)].sort()
}

function blockDay(block: Element, view: 'month' | 'week' | 'agenda'): string | null {
  if (view === 'agenda') {
    const day = block.closest('[role="listitem"][aria-label]')
    return day?.querySelector<HTMLElement>('[data-date]')?.dataset.date ?? null
  }
  return block.closest<HTMLElement>('[data-date]')?.dataset.date ?? null
}

function blockRect(x: number, y: number, width: number, height: number): DOMRect {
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
  return rect
}

describe.each(['ltr', 'rtl'] as const)('CalendarGrid (%s)', (dir) => {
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

  it.each(['month', 'week'] as const)('places a 23:30 Tokyo post on its Tokyo day in %s', async (view) => {
    const entry = entryFixture({ scheduled_at: '2026-12-20T14:30:00Z', text_head: 'Late evening' })
    const { container } = renderGrid({ view, items: [entry] })
    const block = await waitFor(() => {
      const el = container.querySelector<HTMLElement>('[data-job-id="j1"]')
      expect(el).not.toBeNull()
      return el!
    })
    expect(block.closest('[data-date]')).toHaveAttribute('data-date', '2026-12-20')
  })

  it.each(['month', 'week', 'agenda'] as const)('draws a 23:50 post exactly once on its day in %s', async (view) => {
    const entry = entryFixture({ scheduled_at: '2026-12-20T14:50:00Z', text_head: 'Close to midnight' })
    const { container } = renderGrid({ view, items: [entry] })
    const blocks = await waitFor(() => {
      const found = container.querySelectorAll('[data-job-id="j1"]')
      expect(found.length).toBeGreaterThan(0)
      return found
    })
    expect(blocks).toHaveLength(1)
    expect(blockDay(blocks[0], view)).toBe('2026-12-20')
  })

  it('shows three posts and "+2 more" in Month, whose link lists all five', async () => {
    const items = [1, 2, 3, 4, 5].map((n) =>
      entryFixture({
        job_id: `j${String(n)}`,
        scheduled_at: `2026-12-20T0${String(n)}:00:00Z`,
        text_head: `Post ${String(n)}`,
      }),
    )
    const { container } = renderGrid({ view: 'month', items })
    await waitFor(() => {
      expect(container.querySelectorAll('[data-job-id]')).toHaveLength(3)
    })
    const more = screen.getByRole('button', { name: '+2 more' })
    expect(more).toHaveClass('postit-calendar-more')
    expect(more.querySelector('.postit-calendar-more-inner')).not.toBeNull()
    const user = userEvent.setup()
    await user.click(more)
    const dialog = await screen.findByRole('dialog')
    expect(within(dialog).getAllByText(/^Post \d$/)).toHaveLength(5)
    const close = within(dialog).getByRole('button', { name: 'Close' })
    expect(close).toHaveClass('postit-calendar-close')
  })

  it('keeps "+N more" in its own reading direction', async () => {
    const items = [1, 2, 3, 4, 5].map((n) =>
      entryFixture({ job_id: `j${String(n)}`, scheduled_at: `2026-12-20T0${String(n)}:00:00Z` }),
    )
    renderGrid({ view: 'month', items })
    expect((await screen.findByText('+2 more')).tagName).toBe('BDI')
  })

  it('leaves the no-posts text to the page in an empty Agenda', async () => {
    const { container } = renderGrid({ view: 'agenda', items: [] })
    await waitFor(() => {
      expect(container.querySelector('.postit-fc')).not.toBeNull()
    })
    expect(screen.queryByText('Nothing scheduled in these days.')).toBeNull()
  })

  it('hides days outside the work days in Work week and shows seven with seven work days', async () => {
    const five = renderGrid({ view: 'workweek', date: '2026-12-23' })
    await waitFor(() => {
      expect(shownDates(five.container)).toHaveLength(5)
    })
    expect(shownDates(five.container)).toEqual(['2026-12-21', '2026-12-22', '2026-12-23', '2026-12-24', '2026-12-25'])
    five.unmount()

    const seven = renderGrid({
      view: 'workweek',
      date: '2026-12-23',
      week: { firstDay: 0, workDays: [0, 1, 2, 3, 4, 5, 6] },
    })
    await waitFor(() => {
      expect(shownDates(seven.container)).toHaveLength(7)
    })
    expect(shownDates(seven.container)).toEqual([
      '2026-12-20',
      '2026-12-21',
      '2026-12-22',
      '2026-12-23',
      '2026-12-24',
      '2026-12-25',
      '2026-12-26',
    ])
  })

  it('starts the week on Saturday with firstDay 6', async () => {
    const { container } = renderGrid({
      view: 'week',
      date: '2026-12-23',
      week: { firstDay: 6, workDays: [1, 2, 3, 4, 5] },
    })
    await waitFor(() => {
      expect(shownDates(container).length).toBeGreaterThan(0)
    })
    expect(shownDates(container)).toEqual([
      '2026-12-19',
      '2026-12-20',
      '2026-12-21',
      '2026-12-22',
      '2026-12-23',
      '2026-12-24',
      '2026-12-25',
    ])
  })

  it('shows Agenda from December 20 through January 18 and not January 19', async () => {
    const items = [
      entryFixture({ job_id: 'j18', scheduled_at: '2027-01-18T03:00:00Z', text_head: 'Eighteenth' }),
      entryFixture({ job_id: 'j19', scheduled_at: '2027-01-19T03:00:00Z', text_head: 'Nineteenth' }),
    ]
    renderGrid({ view: 'agenda', items })
    expect(await screen.findByText('Eighteenth')).toBeInTheDocument()
    expect(screen.queryByText('Nineteenth')).toBeNull()
  })

  it('keeps both sides of the clock change in New York on the 14th', async () => {
    const items = [
      entryFixture({ job_id: 'j1', scheduled_at: '2027-03-14T06:30:00Z', text_head: 'Before the change' }),
      entryFixture({ job_id: 'j2', scheduled_at: '2027-03-14T07:30:00Z', text_head: 'After the change' }),
    ]
    const { container } = renderGrid({ view: 'week', date: '2027-03-14', zone: 'America/New_York', items })
    await waitFor(() => {
      expect(container.querySelectorAll('[data-job-id]')).toHaveLength(2)
    })
    for (const block of container.querySelectorAll('[data-job-id]')) {
      expect(block.closest('[data-date]')).toHaveAttribute('data-date', '2027-03-14')
    }
  })

  it('calls onOpen once on a click and once on Enter', async () => {
    const item = itemFixture({ scheduled_at: '2026-12-20T01:00:00Z', text_head: 'Open me' })
    const onOpen = vi.fn()
    const { container } = renderGrid({ items: [{ item, pending: false }], onOpen })
    const block = await waitFor(() => {
      const el = container.querySelector<HTMLElement>('[data-job-id="j1"]')
      expect(el).not.toBeNull()
      return el!
    })
    const user = userEvent.setup()
    await user.click(block)
    expect(onOpen).toHaveBeenCalledTimes(1)
    expect(onOpen).toHaveBeenLastCalledWith(item, block)

    onOpen.mockClear()
    block.focus()
    await user.keyboard('{Enter}')
    expect(onOpen).toHaveBeenCalledTimes(1)
    expect(onOpen).toHaveBeenLastCalledWith(item, block)
  })

  it('opens the menu on a right-click and prevents a touch context menu without opening it', async () => {
    const item = itemFixture({ scheduled_at: '2026-12-20T01:00:00Z', text_head: 'Menu me' })
    const onMenu = vi.fn()
    const { container } = renderGrid({ items: [{ item, pending: false }], onMenu })
    const block = await waitFor(() => {
      const el = container.querySelector<HTMLElement>('[data-job-id="j1"]')
      expect(el).not.toBeNull()
      return el!
    })
    block.getBoundingClientRect = () => blockRect(100, 200, 80, 20)

    const mouse = new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: 140, clientY: 210 })
    fireEvent(block, mouse)
    expect(mouse.defaultPrevented).toBe(true)
    expect(onMenu).toHaveBeenCalledTimes(1)
    expect(onMenu).toHaveBeenCalledWith(item, { x: 140, y: 210 }, block)

    onMenu.mockClear()
    const touch = new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: 140, clientY: 210 })
    Object.defineProperty(touch, 'pointerType', { value: 'touch' })
    fireEvent(block, touch)
    expect(touch.defaultPrevented).toBe(true)
    expect(onMenu).not.toHaveBeenCalled()

    // A browser whose touch contextmenu has no pointerType: the pointerdown before it says it was touch.
    onMenu.mockClear()
    fireEvent.pointerDown(block, { bubbles: true, pointerType: 'touch' })
    const bareTouch = new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: 140, clientY: 210 })
    fireEvent(block, bareTouch)
    expect(bareTouch.defaultPrevented).toBe(true)
    expect(onMenu).not.toHaveBeenCalled()

    fireEvent.pointerDown(block, { bubbles: true, pointerType: 'mouse' })
    const mouseAgain = new MouseEvent('contextmenu', { bubbles: true, cancelable: true, clientX: 140, clientY: 210 })
    fireEvent(block, mouseAgain)
    expect(onMenu).toHaveBeenCalledTimes(1)
  })

  it('follows view and date changes through the controller', async () => {
    const { container, rerender, props, clock } = renderGrid({ view: 'month', date: '2026-12-20' })
    await waitFor(() => {
      expect(shownDates(container)).toContain('2026-12-20')
    })
    rerender(
      <ClockProvider clock={clock}>
        <CalendarGrid {...props} view="week" date="2027-01-10" />
      </ClockProvider>,
    )
    await waitFor(() => {
      const dates = shownDates(container)
      expect(dates).toContain('2027-01-10')
      expect(dates).not.toContain('2026-12-20')
    })
    rerender(
      <ClockProvider clock={clock}>
        <CalendarGrid {...props} view="week" date="2027-02-07" />
      </ClockProvider>,
    )
    await waitFor(() => {
      const dates = shownDates(container)
      expect(dates).toContain('2027-02-07')
      expect(dates).not.toContain('2027-01-10')
    })
  })

  it('keeps the opening scroll while the clock moves and recomputes it when the date changes', () => {
    const clock = createTestClock(NOW)
    function Probe({ date }: { date: string }) {
      useNow(60_000)
      return <output data-testid="scroll">{useOpeningScroll('week', date, 'Asia/Tokyo')}</output>
    }
    const { getByTestId, rerender } = render(
      <ClockProvider clock={clock}>
        <Probe date="2026-12-20" />
      </ClockProvider>,
    )
    expect(getByTestId('scroll')).toHaveTextContent('11:00:00')
    act(() => {
      clock.advance(30 * 60_000)
    })
    expect(getByTestId('scroll')).toHaveTextContent('11:00:00')
    rerender(
      <ClockProvider clock={clock}>
        <Probe date="2026-12-21" />
      </ClockProvider>,
    )
    expect(getByTestId('scroll')).toHaveTextContent('11:30:00')
  })
})
