import { screen, waitFor } from '@testing-library/react'
import { accountFixture, platformFixture, postFixture } from '@/test/fixtures'
import { mockPostsServer } from '@/test/postsServer'
import { renderApp } from '@/test/render'
import { ComposerProvider } from './ComposerProvider'
import type { FormatSpec } from './formats'
import { SharedCounters } from './SharedCounters'

const textFormat = (max: number): FormatSpec => ({
  id: 'text',
  media: { aspect_ratios: [], kinds: [], max_count: 0, min_count: 0, mime_types: [], safe_zones: [] },
  text: { max, measure: 'graphemes', required: true },
})

const chirper = platformFixture('p1', 'Chirper', { formats: [textFormat(280)] })

function renderCounters(accounts: ReturnType<typeof accountFixture>[], text = 'Hello') {
  const post = postFixture({ id: 'p1', targets: accounts.map((a) => a.id), text })
  const s = mockPostsServer({ post, accounts, platforms: [chirper] })
  renderApp(
    <ComposerProvider initial={{ post, etag: s.etag() }}>
      <SharedCounters />
    </ComposerProvider>,
  )
}

const counters = () => screen.getAllByText(/ \/ /).map((n) => n.textContent)

describe('SharedCounters', () => {
  it('names the accounts when two accounts of one platform have different limits', async () => {
    renderCounters([
      accountFixture({ id: 'a1', platform: 'p1', display_name: 'Shop', formats: [textFormat(500)] }),
      accountFixture({ id: 'a2', platform: 'p1', display_name: 'Café', formats: [textFormat(1000)] }),
    ])

    await waitFor(() => {
      expect(counters()).toEqual(['5 / 500', '5 / 1,000'])
    })
    expect(screen.getByText('Shop')).toBeInTheDocument()
    expect(screen.getByText('Café')).toBeInTheDocument()
    expect(screen.queryByText('Chirper')).toBeNull()
  })

  it('shows the platform name once when one platform has one limit', async () => {
    renderCounters([
      accountFixture({ id: 'a1', platform: 'p1', display_name: 'Shop' }),
      accountFixture({ id: 'a2', platform: 'p1', display_name: 'Café' }),
    ])

    await waitFor(() => {
      expect(counters()).toEqual(['5 / 280'])
    })
    expect(screen.getByText('Chirper')).toBeInTheDocument()
    expect(screen.queryByText('Shop')).toBeNull()
    expect(screen.queryByText('Café')).toBeNull()
  })
})
