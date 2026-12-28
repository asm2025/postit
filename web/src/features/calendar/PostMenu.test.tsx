import { screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { useState } from 'react'
import { afterAll, afterEach, beforeAll, beforeEach, describe, expect, it, vi } from 'vitest'
import { renderApp } from '@/test/render'
import { menuPoint, notePointerType, PostMenu } from './PostMenu'
import type { CalendarItem } from './queries'

function itemFixture(over: Partial<CalendarItem> = {}): CalendarItem {
  return {
    kind: 'job',
    job_id: 'j1',
    post_id: 'p1',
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

function stubBlock(over: DOMRect = rect(100, 200, 80, 20)): HTMLElement {
  const block = document.createElement('div')
  block.getBoundingClientRect = () => over
  return block
}

describe.each(['ltr', 'rtl'] as const)('PostMenu (%s)', (dir) => {
  const originalTz = process.env.TZ
  beforeAll(() => {
    process.env.TZ = 'America/Los_Angeles'
  })
  afterAll(() => {
    process.env.TZ = originalTz
  })
  beforeEach(() => {
    document.documentElement.dir = dir
    notePointerType(null)
  })
  afterEach(() => {
    document.documentElement.dir = 'ltr'
  })

  it('offers Open post and Move to… when the caller can move the post', async () => {
    renderApp(<PostMenu item={itemFixture()} at={{ x: 20, y: 30 }} onMove={vi.fn()} onClose={vi.fn()} />)
    const menu = await screen.findByRole('menu', { name: 'Post actions' })
    const items = within(menu).getAllByRole('menuitem')
    expect(items.map((item) => item.textContent)).toEqual(['Open post', 'Move to…'])
    expect(within(menu).getByRole('menuitem', { name: 'Open post' })).toHaveAttribute('href', '/publish-jobs/j1')
  })

  it('offers only Open post without onMove', async () => {
    renderApp(<PostMenu item={itemFixture()} at={{ x: 20, y: 30 }} onClose={vi.fn()} />)
    const menu = await screen.findByRole('menu', { name: 'Post actions' })
    expect(
      within(menu)
        .getAllByRole('menuitem')
        .map((item) => item.textContent),
    ).toEqual(['Open post'])
  })

  it('renders no menu without an item', () => {
    renderApp(<PostMenu item={null} at={{ x: 20, y: 30 }} onClose={vi.fn()} />)
    expect(screen.queryByRole('menu')).toBeNull()
  })

  it('calls onMove once and closes when Move to… is chosen', async () => {
    const onMove = vi.fn()
    const onClose = vi.fn()
    function Harness() {
      const [item, setItem] = useState<CalendarItem | null>(itemFixture())
      return (
        <PostMenu
          item={item}
          at={{ x: 20, y: 30 }}
          onMove={onMove}
          onClose={() => {
            onClose()
            setItem(null)
          }}
        />
      )
    }
    renderApp(<Harness />)
    const user = userEvent.setup()
    await user.click(await screen.findByRole('menuitem', { name: 'Move to…' }))
    expect(onMove).toHaveBeenCalledTimes(1)
    expect(onClose).toHaveBeenCalledTimes(1)
    await waitFor(() => {
      expect(screen.queryByRole('menu')).toBeNull()
    })
  })

  it('returns null for a touch press, also when contextmenu omits pointerType', () => {
    const block = stubBlock()
    const event = new MouseEvent('contextmenu', { clientX: 140, clientY: 210 })
    Object.defineProperty(event, 'pointerType', { value: 'touch' })
    expect(menuPoint(event, block)).toBeNull()
    notePointerType('touch')
    const bare = new MouseEvent('contextmenu', { clientX: 140, clientY: 210 })
    expect(menuPoint(bare, block)).toBeNull()
    notePointerType('mouse')
    expect(menuPoint(bare, block)).toEqual({ x: 140, y: 210 })
  })

  it('opens at the pointer when it is over the block', () => {
    const block = stubBlock()
    const event = new MouseEvent('contextmenu', { clientX: 140, clientY: 210 })
    expect(menuPoint(event, block)).toEqual({ x: 140, y: 210 })
  })

  it('falls back to the lower start corner for the keyboard, mirrored in right-to-left', () => {
    const block = stubBlock()
    const event = new MouseEvent('contextmenu', { clientX: 0, clientY: 0 })
    expect(menuPoint(event, block)).toEqual(dir === 'rtl' ? { x: 180, y: 220 } : { x: 100, y: 220 })
  })
})
