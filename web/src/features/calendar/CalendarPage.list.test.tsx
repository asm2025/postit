import { screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it } from 'vitest'
import { accountFixture, API, platformFixture, postFixture, preferencesFixture } from '@/test/fixtures'
import { createTestClock } from '@/test/clock'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { CalendarPage } from './CalendarPage'
import type { CalendarItem } from './queries'

// The page with the real grid: FullCalendar's own "+N more" list closes and moves focus by itself, which the stub in
// `CalendarPage.test.tsx` cannot show.

const ITEMS: CalendarItem[] = [1, 2, 3, 4, 5].map((n) => ({
  kind: 'job',
  job_id: `j${String(n)}`,
  post_id: `p${String(n)}`,
  scheduled_at: `2026-12-20T0${String(n + 3)}:00:00Z`,
  status: 'scheduled',
  campaign_id: null,
  campaign_color: null,
  text_head: `Job ${String(n)}`,
  account_ids: ['a1'],
  etag: '"v1"',
}))

function mockBackend() {
  server.use(
    http.get(`${API}/api/v1/me/preferences`, () => HttpResponse.json(preferencesFixture({ timezone: 'Asia/Tokyo' }))),
    http.get(`${API}/api/v1/calendar`, () => HttpResponse.json({ items: ITEMS })),
    http.get(`${API}/api/v1/posts/:id`, ({ params }) =>
      HttpResponse.json(postFixture({ id: String(params.id), text: 'Full post text', link: 'https://example.com/x' })),
    ),
    http.get(`${API}/api/v1/accounts`, () =>
      HttpResponse.json({ data: [accountFixture({ id: 'a1' })], page: 1, page_size: 100, total: 1 }),
    ),
    http.get(`${API}/api/v1/platforms`, () => HttpResponse.json([platformFixture('p1', 'Chirper')])),
    http.get(`${API}/api/v1/platforms/:id/icon`, () => new HttpResponse(null, { status: 404 })),
    http.get(`${API}/api/v1/campaigns`, () => HttpResponse.json({ data: [], page: 1, page_size: 100, total: 0 })),
  )
}

describe.each(['ltr', 'rtl'] as const)('CalendarPage with the real "+N more" list (%s)', (dir) => {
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

  it('keeps a post enlarged from the list open when the user presses inside it', async () => {
    mockBackend()
    renderApp(<CalendarPage />, {
      route: '/calendar?view=month&date=2026-12-20',
      clock: createTestClock(Date.parse('2026-12-20T03:00:00Z')),
    })
    const user = userEvent.setup()
    await user.click(await screen.findByRole('button', { name: '+2 more' }))
    const listed = await waitFor(() => {
      const el = document.querySelector<HTMLElement>('.postit-calendar-popover [data-job-id="j5"]')
      expect(el).not.toBeNull()
      return el!
    })
    await user.click(listed)
    const details = await screen.findByRole('dialog', { name: 'Post details' })
    await user.click(await within(details).findByRole('link', { name: 'https://example.com/x' }))
    await waitFor(() => {
      expect(document.querySelector('.postit-calendar-popover')).toBeNull()
    })
    expect(screen.getByRole('dialog', { name: 'Post details' })).toBeInTheDocument()
  })
})
