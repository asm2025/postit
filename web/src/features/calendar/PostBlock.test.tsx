import { render, screen } from '@testing-library/react'
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it } from 'vitest'
import type { JobStatus } from '@/features/queue/queries'
import { PostBlock } from './PostBlock'
import type { CalendarItem, DayItem } from './queries'

function itemFixture(over: Partial<CalendarItem> = {}): CalendarItem {
  return {
    kind: 'job',
    job_id: 'j1',
    post_id: 'p1',
    // 9:07 AM in Asia/Tokyo.
    scheduled_at: '2026-12-30T00:07:00Z',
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

const STATUSES: JobStatus[] = ['scheduled', 'publishing', 'published', 'canceled', 'failed', 'partial']
const FINISHED: JobStatus[] = ['published', 'canceled', 'failed', 'partial']

describe.each(['ltr', 'rtl'] as const)('PostBlock (%s)', (dir) => {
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

  it('speaks its time, text, and status as its only accessible text', () => {
    render(
      <button type="button">
        <PostBlock entry={entryFixture({ text_head: 'Teaser' })} zone="Asia/Tokyo" />
      </button>,
    )
    expect(screen.getByRole('button', { name: '9:07 AM, Teaser, Scheduled' })).toBeInTheDocument()
    expect(screen.getByText('Teaser').closest('[aria-hidden="true"]')).not.toBeNull()
  })

  it('keeps the time in its own reading direction, so right-to-left does not show "AM 9:07"', () => {
    render(<PostBlock entry={entryFixture()} zone="Asia/Tokyo" />)
    const time = screen.getByText('9:07 AM')
    expect(time.tagName).toBe('BDI')
    expect(time).toHaveAttribute('dir', 'auto')
  })

  it('shows the existing no-text string for an empty first line', () => {
    render(
      <button type="button">
        <PostBlock entry={entryFixture({ text_head: '' })} zone="Asia/Tokyo" />
      </button>,
    )
    expect(screen.getByRole('button', { name: '9:07 AM, No text, Scheduled' })).toBeInTheDocument()
    expect(screen.getByText('No text')).toBeInTheDocument()
  })

  it('draws a different glyph for each of the six statuses', () => {
    const glyphs = new Set<string>()
    for (const status of STATUSES) {
      const { container, unmount } = render(<PostBlock entry={entryFixture({ status })} zone="Asia/Tokyo" />)
      const glyph = container.querySelector<HTMLElement>('[data-glyph]')
      expect(glyph).not.toBeNull()
      expect(glyph).toHaveAttribute('data-glyph', status)
      expect(glyph).toHaveAttribute('aria-hidden', 'true')
      const drawn = glyph?.textContent.trim() ?? ''
      expect(drawn).not.toBe('')
      glyphs.add(drawn)
      unmount()
    }
    expect(glyphs.size).toBe(STATUSES.length)
  })

  it.each(FINISHED)('a finished (%s) post is muted by color, never by opacity', (status) => {
    const { container } = render(<PostBlock entry={entryFixture({ status })} zone="Asia/Tokyo" />)
    const block = container.firstElementChild as HTMLElement
    expect(block).toHaveClass('text-muted-foreground')
    expect(block.className).not.toMatch(/opacity-/)
  })

  it.each(['scheduled', 'publishing'] as const)('an open (%s) post keeps the normal text color', (status) => {
    const { container } = render(<PostBlock entry={entryFixture({ status })} zone="Asia/Tokyo" />)
    expect(container.firstElementChild).not.toHaveClass('text-muted-foreground')
  })

  it('draws a pending move with a dashed border', () => {
    const { container } = render(<PostBlock entry={entryFixture({}, true)} zone="Asia/Tokyo" />)
    expect(container.firstElementChild).toHaveClass('border-dashed')
  })

  it('does not dash a settled block', () => {
    const { container } = render(<PostBlock entry={entryFixture()} zone="Asia/Tokyo" />)
    expect(container.firstElementChild).not.toHaveClass('border-dashed')
  })

  it('tints a campaign block with its color mixed into the surface, and uses raised without one', () => {
    const { container, unmount } = render(<PostBlock entry={entryFixture()} zone="Asia/Tokyo" />)
    const plain = container.firstElementChild as HTMLElement
    expect(plain).toHaveClass('bg-raised')
    expect(plain.style.backgroundColor).toBe('')
    unmount()

    const { container: tinted } = render(
      <PostBlock entry={entryFixture({ campaign_id: 'c1', campaign_color: '#0091FF' })} zone="Asia/Tokyo" />,
    )
    const colored = tinted.firstElementChild as HTMLElement
    expect(colored).not.toHaveClass('bg-raised')
    expect(colored.style.backgroundColor).toContain('#0091FF')
    expect(colored.style.backgroundColor).toContain('color-mix')
  })
})
