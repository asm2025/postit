import { screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { API, accountFixture, platformFixture, postFixture, type Post } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { mediaFixture } from '@/test/uploadServer'
import { PostDetails } from './PostDetails'
import type { CalendarItem, DayItem } from './queries'

const ENTRY: DayItem = {
  item: {
    kind: 'job',
    job_id: 'j1',
    post_id: 'p1',
    // Wed, Dec 30, 9:07 AM in Asia/Tokyo.
    scheduled_at: '2026-12-30T00:07:00Z',
    status: 'scheduled',
    campaign_id: 'c1',
    campaign_color: '#0091FF',
    text_head: 'First line',
    account_ids: ['a1', 'a2'],
    etag: '"v1"',
  } satisfies CalendarItem,
  pending: false,
}

function rect(x: number, y: number, width: number, height: number): DOMRect {
  const r = {
    x,
    y,
    left: x,
    top: y,
    right: x + width,
    bottom: y + height,
    width,
    height,
    toJSON: () => r,
  }
  return r
}

function postData(over: Partial<Post> = {}): Post {
  return postFixture({
    id: 'p1',
    text: 'First line\nSecond line\nThird line',
    link: 'https://example.com/sale',
    media: [
      { media_id: 'm1', position: 0, alt_text: null },
      { media_id: 'm2', position: 1, alt_text: null },
    ],
    targets: ['a1', 'a2'],
    ...over,
  })
}

function mockBackend(opts: { post?: Post; wait?: Promise<void>; postFails?: boolean } = {}) {
  server.use(
    http.get(`${API}/api/v1/posts/:id`, async () => {
      if (opts.wait) await opts.wait
      if (opts.postFails) {
        return HttpResponse.json(
          { code: 'internal', status: 500 },
          { status: 500, headers: { 'Content-Type': 'application/problem+json' } },
        )
      }
      return HttpResponse.json(opts.post ?? postData())
    }),
    http.get(`${API}/api/v1/media/:id`, ({ params }) => {
      const id = String(params.id)
      return HttpResponse.json(
        mediaFixture({
          id,
          original_filename: id === 'm1' ? 'one.png' : 'two.png',
          has_thumbnail: false,
        }),
      )
    }),
    http.get(`${API}/api/v1/accounts`, () =>
      HttpResponse.json({
        data: [
          accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' }),
          accountFixture({ id: 'a2', display_name: 'Studio', platform: 'p1' }),
        ],
        page: 1,
        page_size: 100,
        total: 2,
      }),
    ),
    http.get(`${API}/api/v1/platforms`, () => HttpResponse.json([platformFixture('p1', 'Chirper')])),
    http.get(`${API}/api/v1/platforms/:id/icon`, () => new HttpResponse(null, { status: 404 })),
  )
}

function renderDetails(
  over: { entry?: DayItem; anchor?: DOMRect; campaignName?: string | null; onMove?: () => void } = {},
) {
  const onClose = vi.fn()
  const onMove = over.onMove ?? vi.fn()
  renderApp(
    <PostDetails
      entry={over.entry ?? ENTRY}
      anchor={over.anchor ?? rect(100, 100, 240, 32)}
      zone="Asia/Tokyo"
      campaignName={over.campaignName === undefined ? 'Spring' : over.campaignName}
      onMove={onMove}
      onClose={onClose}
    />,
  )
  return { onClose, onMove }
}

describe.each(['ltr', 'rtl'] as const)('PostDetails (%s)', (dir) => {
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

  it('shows the first line at once, loads the rest, and keeps its line breaks', async () => {
    let release!: () => void
    const gate = new Promise<void>((resolve) => {
      release = resolve
    })
    mockBackend({ wait: gate })
    renderDetails()
    expect(await screen.findByRole('dialog', { name: 'Post details' })).toBeInTheDocument()
    expect(screen.getByText('First line')).toBeInTheDocument()
    expect(screen.getByText('Loading the whole post…')).toBeInTheDocument()
    expect(screen.queryByText(/Second line/)).toBeNull()

    release()
    await waitFor(() => {
      const full = screen.getByText(/Second line/)
      expect(full.textContent).toBe('First line\nSecond line\nThird line')
      expect(full.closest('p')).toHaveClass('whitespace-pre-wrap')
    })
    expect(screen.queryByText('Loading the whole post…')).toBeNull()
    expect(screen.queryByText('Some accounts get their own version of this post.')).toBeNull()
  })

  it('shows the post: date and time, status, text, photos, link, accounts, campaign, and own versions', async () => {
    mockBackend({
      post: postData({
        overrides: [
          {
            account_id: 'a1',
            options: {},
            patch: {},
            updated_at: '2026-12-30T00:00:00Z',
          },
        ],
      }),
    })
    renderDetails()
    await screen.findByText(/Third line/)
    expect(screen.getByText('Wed, Dec 30, 9:07 AM')).toBeInTheDocument()
    expect(screen.getByText('Scheduled')).toBeInTheDocument()
    expect(screen.getByRole('link', { name: 'https://example.com/sale' })).toHaveAttribute(
      'href',
      'https://example.com/sale',
    )
    expect(await screen.findByText('one.png')).toBeInTheDocument()
    expect(screen.getByText('two.png')).toBeInTheDocument()
    expect(await screen.findByText('Shop')).toBeInTheDocument()
    expect(screen.getByText('Studio')).toBeInTheDocument()
    expect(screen.getByText('Spring')).toBeInTheDocument()
    expect(screen.getByText('Some accounts get their own version of this post.')).toBeInTheDocument()
  })

  it.each(['javascript:alert(1)', 'data:text/html,hello'])('renders no link for the %s scheme', async (link) => {
    mockBackend({ post: postData({ link }) })
    renderDetails()
    await screen.findByText(/Third line/)
    expect(screen.queryByRole('link')).toBeNull()
    expect(screen.queryByText(link)).toBeNull()
    expect(document.querySelector('a')).toBeNull()
  })

  it('keeps the first line and shows the error when the post fails to load', async () => {
    mockBackend({ postFails: true })
    renderDetails()
    expect(await screen.findByRole('alert')).toHaveTextContent('Something went wrong on the server.')
    expect(screen.getByText('First line')).toBeInTheDocument()
    expect(screen.queryByText('Loading the whole post…')).toBeNull()
  })

  it('has only the More options button and no link to the job outside the menu', async () => {
    mockBackend()
    renderDetails()
    await screen.findByText(/Third line/)
    const buttons = screen.getAllByRole('button')
    expect(buttons).toHaveLength(1)
    expect(buttons[0]).toHaveAccessibleName('More options')
    expect(screen.queryByRole('link', { name: 'Open post' })).toBeNull()
    expect(document.querySelector('a[href="/publish-jobs/j1"]')).toBeNull()
  })

  it('opens the post menu from More options while the post stays enlarged', async () => {
    mockBackend()
    renderDetails()
    const user = userEvent.setup()
    await screen.findByText(/Third line/)
    const more = screen.getByRole('button', { name: 'More options' })
    expect(more).toHaveAttribute('aria-haspopup', 'menu')
    expect(more).toHaveAttribute('aria-expanded', 'false')
    await user.click(more)
    expect(more).toHaveAttribute('aria-expanded', 'true')
    const menu = await screen.findByRole('menu')
    expect(within(menu).getByRole('menuitem', { name: 'Open post' })).toHaveAttribute('href', '/publish-jobs/j1')
    expect(within(menu).getByRole('menuitem', { name: 'Move to…' })).toBeInTheDocument()
    // The menu is modal, so it hides the rest from assistive tech; the post is still enlarged in the document.
    expect(screen.getByText('Wed, Dec 30, 9:07 AM')).toBeInTheDocument()
    expect(document.querySelector('[data-slot="popover-content"]')).not.toBeNull()
  })

  it('calls onClose on Escape', async () => {
    mockBackend()
    const { onClose } = renderDetails()
    const user = userEvent.setup()
    await screen.findByRole('dialog', { name: 'Post details' })
    screen.getByRole('button', { name: 'More options' }).focus()
    await user.keyboard('{Escape}')
    expect(onClose).toHaveBeenCalledTimes(1)
  })

  it('stays inside the window and scrolls a long post', async () => {
    mockBackend()
    renderDetails()
    const dialog = await screen.findByRole('dialog', { name: 'Post details' })
    expect(dialog).toHaveClass('max-w-[min(28rem,var(--radix-popover-content-available-width))]')
    expect(dialog).toHaveClass('max-h-(--radix-popover-content-available-height)', 'overflow-y-auto')
  })

  it('covers the block at least as wide as it and 18.75rem, grows from its corner, and respects reduced motion', async () => {
    mockBackend()
    renderDetails({ anchor: rect(120, 80, 320, 32) })
    const dialog = await screen.findByRole('dialog', { name: 'Post details' })
    expect(dialog.style.minWidth).toBe('max(320px, 18.75rem)')
    expect(dialog).toHaveClass('origin-(--radix-popover-content-transform-origin)')
    expect(dialog).toHaveClass('motion-reduce:animate-none')
    expect(dialog).toHaveAttribute('data-align', dir === 'rtl' ? 'end' : 'start')
  })
})
