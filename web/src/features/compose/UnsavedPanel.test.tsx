import { screen } from '@testing-library/react'
import { http, HttpResponse } from 'msw'
import { accountFixture, API } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { UnsavedPanel } from './UnsavedPanel'
import type { UnsavedSnapshot } from './state'

const snapshot: UnsavedSnapshot = {
  base: { text: 'mine', link: null, tags: [], media: [], disclose_ai_generated: false, campaign_id: null },
  targets: ['a1'],
  overrides: { a1: { patch: { text: 'own words' }, options: {} } },
  removed: ['a2'],
  generationId: null,
}

describe('UnsavedPanel', () => {
  it('names each account in its own direction, so a name in the other script cannot reorder the line', async () => {
    server.use(
      http.get(`${API}/api/v1/accounts`, () =>
        HttpResponse.json({
          data: [
            accountFixture({ id: 'a1', display_name: 'متجر' }),
            accountFixture({ id: 'a2', display_name: 'Café' }),
          ],
          page: 1,
          page_size: 100,
          total: 2,
        }),
      ),
    )
    renderApp(<UnsavedPanel snapshot={snapshot} onReapply={() => undefined} onDismiss={() => undefined} />)

    expect(await screen.findByText('Changes for ⁨متجر⁩')).toBeInTheDocument()
    expect(screen.getByText('Back to the shared post for ⁨Café⁩')).toBeInTheDocument()
  })

  it('names every field a change holds, not only its text', async () => {
    renderApp(
      <UnsavedPanel
        snapshot={{
          base: { tags: ['spring'] },
          targets: null,
          overrides: { a1: { patch: { link: 'https://a.example/' }, options: {} } },
          removed: [],
          generationId: null,
        }}
        onReapply={() => undefined}
        onDismiss={() => undefined}
      />,
    )

    expect(await screen.findByText('Also changed: the tags')).toBeInTheDocument()
    expect(screen.getByText('Also changed: the link')).toBeInTheDocument()
    expect(screen.queryByText('Changed which accounts it goes to')).toBeNull()
  })
})
