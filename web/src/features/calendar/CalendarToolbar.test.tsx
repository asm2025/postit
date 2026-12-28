import { render, screen, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import type { Week } from '@/features/me/week'
import type { Ymd } from '@/lib/zone'
import { CalendarToolbar } from './CalendarToolbar'
import type { CalendarView } from './range'

const WEEK: Week = { firstDay: 0, workDays: [1, 2, 3, 4, 5] }
const VIEWS: CalendarView[] = ['month', 'week', 'workweek', 'agenda']
const VIEW_LABEL: Record<CalendarView, string> = {
  month: 'Month',
  week: 'Week',
  workweek: 'Work week',
  agenda: 'Agenda',
}
const PERIOD_NOUN: Record<CalendarView, string> = {
  month: 'month',
  week: 'week',
  workweek: 'work week',
  agenda: '30 days',
}

interface RenderOptions {
  view?: CalendarView
  date?: Ymd
  today?: Ymd
  campaign?: string
  week?: Week
  onStep?: (step: -1 | 0 | 1) => void
  onView?: (view: CalendarView) => void
  onCampaign?: (value: string) => void
}

function renderToolbar(over: RenderOptions = {}) {
  const props = {
    view: over.view ?? 'month',
    date: over.date ?? '2026-12-20',
    today: over.today ?? '2026-12-20',
    localeTag: 'en-US',
    week: over.week ?? WEEK,
    campaign: over.campaign ?? '',
    campaigns: [{ id: 'c1', name: 'Spring' }],
    onStep: over.onStep ?? vi.fn(),
    onView: over.onView ?? vi.fn(),
    onCampaign: over.onCampaign ?? vi.fn(),
  }
  return { ...render(<CalendarToolbar {...props} />), props }
}

function follows(a: Element, b: Element): boolean {
  return Boolean(a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING)
}

describe.each(['ltr', 'rtl'] as const)('CalendarToolbar (%s)', (dir) => {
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

  it('orders the controls Today, campaign filter, previous, next, title, then the four views', () => {
    renderToolbar()
    const today = screen.getByRole('button', { name: 'Today' })
    const filter = screen.getByRole('combobox', { name: 'All campaigns' })
    const previous = screen.getByRole('button', { name: 'Previous month' })
    const next = screen.getByRole('button', { name: 'Next month' })
    const title = screen.getByRole('heading', { level: 2 })
    const views = VIEWS.map((v) => screen.getByRole('button', { name: VIEW_LABEL[v] }))
    const ordered = [today, filter, previous, next, title, ...views]
    for (let i = 1; i < ordered.length; i++) {
      expect(follows(ordered[i - 1], ordered[i]), String(i)).toBe(true)
    }
    expect(title.parentElement?.lastElementChild).toBe(title)
    expect(
      within(title.parentElement!)
        .queryAllByRole('button')
        .map((b) => b.textContent),
    ).toEqual([expect.any(String), expect.any(String)])
    expect(ordered[0].parentElement).toHaveClass('postit-calendar-toolbar-grid')
    expect(ordered[0].closest('.postit-calendar-toolbar')).not.toBeNull()
  })

  it.each(VIEWS)('names the arrows for the %s view', (view) => {
    renderToolbar({ view })
    const noun = PERIOD_NOUN[view]
    const previous = screen.getByRole('button', { name: `Previous ${noun}` })
    const next = screen.getByRole('button', { name: `Next ${noun}` })
    expect(previous).toHaveAttribute('title', `Previous ${noun}`)
    expect(next).toHaveAttribute('title', `Next ${noun}`)
    expect(previous.querySelector('svg')).toHaveClass('rtl:rotate-180')
    expect(next.querySelector('svg')).toHaveClass('rtl:rotate-180')
  })

  it('moves by -1, 0, and +1', async () => {
    const onStep = vi.fn()
    renderToolbar({ view: 'month', date: '2026-12-20', today: '2027-01-05', onStep })
    const user = userEvent.setup()
    await user.click(screen.getByRole('button', { name: 'Previous month' }))
    await user.click(screen.getByRole('button', { name: 'Next month' }))
    expect(onStep.mock.calls).toEqual([[-1], [1]])
    const today = screen.getByRole('button', { name: 'Today' })
    expect(today).toBeEnabled()
    await user.click(today)
    expect(onStep.mock.calls).toEqual([[-1], [1], [0]])
  })

  it('disables Today while today is in the month', () => {
    const first = renderToolbar({ view: 'month', date: '2026-12-20', today: '2026-12-10' })
    expect(screen.getByRole('button', { name: 'Today' })).toBeDisabled()
    first.unmount()
    renderToolbar({ view: 'month', date: '2026-12-20', today: '2027-01-05' })
    expect(screen.getByRole('button', { name: 'Today' })).toBeEnabled()
  })

  it('disables Today while today is in the week and in the 30 days', () => {
    const weekIn = renderToolbar({ view: 'week', date: '2026-12-20', today: '2026-12-23' })
    expect(screen.getByRole('button', { name: 'Today' })).toBeDisabled()
    weekIn.unmount()
    const weekOut = renderToolbar({ view: 'week', date: '2026-12-20', today: '2026-12-27' })
    expect(screen.getByRole('button', { name: 'Today' })).toBeEnabled()
    weekOut.unmount()
    const agendaIn = renderToolbar({ view: 'agenda', date: '2026-12-20', today: '2027-01-18' })
    expect(screen.getByRole('button', { name: 'Today' })).toBeDisabled()
    agendaIn.unmount()
    renderToolbar({ view: 'agenda', date: '2026-12-20', today: '2027-01-19' })
    expect(screen.getByRole('button', { name: 'Today' })).toBeEnabled()
  })

  it('disables Today in Work week when today is anywhere in that week, even on a day off', () => {
    const saturday = renderToolbar({ view: 'workweek', date: '2026-12-23', today: '2026-12-26' })
    expect(screen.getByRole('button', { name: 'Today' })).toBeDisabled()
    saturday.unmount()
    const sunday = renderToolbar({ view: 'workweek', date: '2026-12-23', today: '2026-12-27' })
    expect(screen.getByRole('button', { name: 'Today' })).toBeEnabled()
    sunday.unmount()
    const inWeek = renderToolbar({ view: 'workweek', date: '2026-12-23', today: '2026-12-22' })
    expect(screen.getByRole('button', { name: 'Today' })).toBeDisabled()
    inWeek.unmount()
    renderToolbar({
      view: 'workweek',
      date: '2026-12-23',
      today: '2026-12-26',
      week: { firstDay: 1, workDays: [1, 2, 3, 4, 5] },
    })
    expect(screen.getByRole('button', { name: 'Today' })).toBeDisabled()
  })

  it('marks the current view pressed and lists the four views in order', () => {
    for (const view of VIEWS) {
      const r = renderToolbar({ view })
      const buttons = VIEWS.map((v) => screen.getByRole('button', { name: VIEW_LABEL[v] }))
      expect(buttons.map((b) => b.getAttribute('aria-pressed'))).toEqual(VIEWS.map((v) => String(v === view)))
      expect(buttons.every((b) => b.className.includes('font-medium'))).toBe(true)
      expect(buttons.some((b) => b.className.includes('font-semibold'))).toBe(false)
      expect(buttons.every((b) => b.parentElement?.classList.contains('postit-calendar-views'))).toBe(true)
      for (const [i, v] of VIEWS.entries()) {
        if (v === view) expect(buttons[i]).toHaveClass('bg-pink', 'text-on-pink')
        else expect(buttons[i]).not.toHaveClass('bg-pink')
      }
      r.unmount()
    }
  })

  it('calls onView with the chosen view', async () => {
    const onView = vi.fn()
    renderToolbar({ onView })
    const user = userEvent.setup()
    for (const v of VIEWS) {
      await user.click(screen.getByRole('button', { name: VIEW_LABEL[v] }))
      expect(onView).toHaveBeenLastCalledWith(v)
    }
  })

  it('shows no time zone and no zone link', () => {
    renderToolbar({ view: 'month', date: '2026-12-20' })
    expect(screen.queryByText(/Times in/)).toBeNull()
    expect(screen.queryByRole('link')).toBeNull()
  })

  it('puts the campaign filter in an 11rem fill box and keeps the title on one line', () => {
    renderToolbar()
    const filter = screen.getByRole('combobox', { name: 'All campaigns' })
    expect(filter.parentElement).toHaveClass('w-44')
    expect(filter).toHaveClass('w-full')
    const title = screen.getByRole('heading', { level: 2 })
    expect(title).toHaveClass('min-w-0', 'truncate')
    expect(title).toHaveTextContent('December 2026')
  })
})
