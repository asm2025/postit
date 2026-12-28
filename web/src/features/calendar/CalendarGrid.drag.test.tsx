import type { CalendarOptions, EventDropInfo } from '@fullcalendar/react'
import { render } from '@testing-library/react'
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { ClockProvider } from '@/lib/clock'
import { createTestClock } from '@/test/clock'
import { CalendarGrid } from './CalendarGrid'
import type { WallTime } from './moves'
import type { CalendarItem } from './queries'

// jsdom has no layout, so nothing can be dragged: these tests keep FullCalendar's props and call its drag handlers.
const fc = vi.hoisted(() => ({ options: null as CalendarOptions | null }))
vi.mock('@fullcalendar/react', async (original) => ({
  ...(await original<typeof import('@fullcalendar/react')>()),
  default: (options: CalendarOptions) => {
    fc.options = options
    return null
  },
}))

const PICKED: CalendarItem = {
  kind: 'job',
  job_id: 'j1',
  post_id: 'p1',
  scheduled_at: '2026-12-21T01:00:00Z', // Monday 10:00 in Tokyo
  status: 'scheduled',
  campaign_id: null,
  campaign_color: null,
  text_head: 'Teaser',
  account_ids: ['a1'],
  etag: '"v1"',
}

function renderGrid(onDrop: (item: CalendarItem, at: WallTime) => void) {
  const clock = createTestClock(Date.parse('2026-12-20T03:00:00Z'))
  const grid = (items: CalendarItem[]) => (
    <ClockProvider clock={clock}>
      <CalendarGrid
        view="week"
        date="2026-12-20"
        zone="Asia/Tokyo"
        localeTag="en-US"
        week={{ firstDay: 0, workDays: [1, 2, 3, 4, 5] }}
        items={items.map((item) => ({ item, pending: false }))}
        canMove
        onOpen={vi.fn()}
        onMenu={vi.fn()}
        onDrop={onDrop}
      />
    </ClockProvider>
  )
  const { rerender } = render(grid([PICKED]))
  return {
    refetch: (items: CalendarItem[]) => {
      rerender(grid(items))
    },
  }
}

function pickUp() {
  fc.options?.eventDragStart?.({ event: { id: 'j1' } } as never)
}

/** Drops the post one day later, in FullCalendar's own order: the drag stops, then the drop is reported. */
function dropNextDay() {
  const revert = vi.fn()
  fc.options?.eventDragStop?.({ event: { id: 'j1' } } as never)
  fc.options?.eventDrop?.({
    event: { id: 'j1' },
    delta: { years: 0, months: 0, days: 1, milliseconds: 0 },
    revert,
  } as unknown as EventDropInfo)
  return revert
}

describe.each(['ltr', 'rtl'] as const)('CalendarGrid drags (%s)', (dir) => {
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

  it('drops the post as it was picked up, so a change made during the drag is refused by the server', () => {
    const onDrop = vi.fn()
    const { refetch } = renderGrid(onDrop)
    pickUp()
    refetch([{ ...PICKED, scheduled_at: '2026-12-25T06:00:00Z', etag: '"v2"' }])
    const revert = dropNextDay()
    expect(revert).toHaveBeenCalledTimes(1)
    expect(onDrop).toHaveBeenCalledExactlyOnceWith(PICKED, { local: '2026-12-22T10:00:00', zone: 'Asia/Tokyo' })
  })

  it('reverts and still reports a post that a refresh removed during the drag', () => {
    const onDrop = vi.fn()
    const { refetch } = renderGrid(onDrop)
    pickUp()
    refetch([])
    const revert = dropNextDay()
    expect(revert).toHaveBeenCalledTimes(1)
    expect(onDrop).toHaveBeenCalledExactlyOnceWith(PICKED, { local: '2026-12-22T10:00:00', zone: 'Asia/Tokyo' })
  })
})
