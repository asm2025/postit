/// <reference types="node" />
import { readFileSync } from 'node:fs'
import path from 'node:path'
import { screen, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { Route, Routes } from 'react-router'
import enAi from '@/i18n/en-US/ai.json'
import { aiGenerationFixture, aiPresetFixture } from '@/test/aiFixtures'
import { API, meFixture } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { HistoryPage } from './HistoryPage'
import { RequireAi } from './RequireAi'

const ME = meFixture()
const DELEGATE = '00000000-0000-7000-8000-0000000000d9'
const spec = JSON.parse(readFileSync(path.join(import.meta.dirname, '../../../../backend/openapi.json'), 'utf8')) as {
  components: { schemas: { AiModeDto: { enum: string[] }; AiGenerationOutcomeDto: { enum: string[] } } }
}

function app() {
  return (
    <Routes>
      <Route element={<RequireAi />}>
        <Route path="/ai/history" element={<HistoryPage />} />
      </Route>
    </Routes>
  )
}

function mock(rows: unknown[], total = rows.length) {
  const asked: string[] = []
  server.use(
    http.get(`${API}/api/v1/ai/presets`, () => HttpResponse.json([aiPresetFixture()])),
    http.get(`${API}/api/v1/me`, () => HttpResponse.json(ME)),
    http.get(`${API}/api/v1/delegations`, () =>
      HttpResponse.json({
        data: [{ delegate: { id: DELEGATE, display_name: 'Dee Delegate' } }],
        page: 1,
        page_size: 100,
        total: 1,
      }),
    ),
    http.get(`${API}/api/v1/ai/generations`, ({ request }) => {
      asked.push(new URL(request.url).search)
      return HttpResponse.json({ data: rows, page: 1, page_size: 20, total })
    }),
  )
  return asked
}

describe('HistoryPage', () => {
  it('every mode and outcome has a label', () => {
    for (const mode of spec.components.schemas.AiModeDto.enum) {
      expect(Object.hasOwn(enAi.mode, mode), `ai.mode.${mode}`).toBe(true)
    }
    for (const outcome of spec.components.schemas.AiGenerationOutcomeDto.enum) {
      expect(Object.hasOwn(enAi.outcome, outcome), `ai.outcome.${outcome}`).toBe(true)
    }
  })

  it('history shows outcomes and hides prompts not kept', async () => {
    mock([
      aiGenerationFixture({ id: 'g1', outcome: 'ok', prompt: 'Write about our spring sale', post_id: 'post-1' }),
      aiGenerationFixture({
        id: 'g2',
        outcome: 'invalid_output',
        prompt: null,
        mode: 'reply',
        input_tokens: null,
        output_tokens: null,
      }),
      aiGenerationFixture({ id: 'g3', outcome: 'failed', mode: 'rewrite', provider_id: null, provider_name: null }),
    ])
    const user = userEvent.setup()
    renderApp(null, { routes: app(), route: '/ai/history' })
    const table = await screen.findByRole('table', { name: 'Generation history' })
    const rows = within(table).getAllByRole('row').slice(1)
    expect(rows).toHaveLength(3)
    expect(within(rows[0]).getByText('Written')).toBeInTheDocument()
    expect(within(rows[0]).getByText('Post')).toBeInTheDocument()
    expect(within(rows[0]).getByText('120 / 80')).toBeInTheDocument()
    expect(within(rows[0]).getByRole('link', { name: 'Open the post' })).toHaveAttribute('href', '/compose/post-1')
    expect(within(rows[1]).getByText('Unusable output')).toBeInTheDocument()
    expect(within(rows[1]).getByText('Reply')).toBeInTheDocument()
    expect(within(rows[1]).getByText('Not kept')).toBeInTheDocument()
    expect(within(rows[2]).getByText('Failed')).toBeInTheDocument()
    expect(within(rows[2]).getByText('Rewrite')).toBeInTheDocument()
    expect(within(rows[2]).getByText('Deleted provider')).toBeInTheDocument()
    // A kept prompt opens on request and keeps its own direction.
    expect(screen.getByText('Write about our spring sale')).not.toBeVisible()
    await user.click(within(rows[0]).getByText('Show prompt'))
    expect(within(rows[0]).getByText('Write about our spring sale')).toHaveAttribute('dir', 'auto')
  })

  it('history labels a deleted actor and people it can name', async () => {
    mock([
      aiGenerationFixture({ id: 'g1', actor: ME.id }),
      aiGenerationFixture({ id: 'g2', actor: DELEGATE }),
      aiGenerationFixture({ id: 'g3', actor: '00000000-0000-7000-8000-0000000000ee' }),
      aiGenerationFixture({ id: 'g4', actor: null }),
    ])
    renderApp(null, { routes: app(), route: '/ai/history' })
    const table = await screen.findByRole('table', { name: 'Generation history' })
    const who = within(table)
      .getAllByRole('row')
      .slice(1)
      .map((r) => within(r).getAllByRole('cell')[1].textContent)
    expect(who).toEqual(['You', 'Dee Delegate', 'Someone with access', 'Someone who no longer has access'])
  })

  it('pages on the server and keeps the page in the URL', async () => {
    const asked = mock([aiGenerationFixture()], 45)
    renderApp(null, { routes: app(), route: '/ai/history?page=2' })
    await screen.findByRole('table', { name: 'Generation history' })
    expect(asked[0]).toContain('page=2')
    expect(asked[0]).toContain('page_size=20')
  })

  it('says so when there is no history', async () => {
    mock([])
    renderApp(null, { routes: app(), route: '/ai/history' })
    expect(await screen.findByText('No generations yet')).toBeInTheDocument()
  })
})
