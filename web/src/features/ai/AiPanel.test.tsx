import { act, fireEvent, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { delay, http, HttpResponse } from 'msw'
import { vi } from 'vitest'
import { ComposerProvider, useComposer } from '@/features/compose/ComposerProvider'
import { ComposerRoute } from '@/features/compose/ComposerPage'
import { aiDelegateProviderFixture, aiModelFixture, aiOwnerProviderFixture, aiPresetFixture } from '@/test/aiFixtures'
import { accountFixture, API, delegatedWorkspaceFixture, ownWorkspaceFixture, postFixture } from '@/test/fixtures'
import { mockPostsServer } from '@/test/postsServer'
import { renderApp, renderRouted } from '@/test/render'
import { server } from '@/test/server'
import { AiPanel } from './AiPanel'
import { useAiGenerate } from './useAiGenerate'
import type { Generation } from './queries'

const OWNER = '00000000-0000-7000-8000-0000000000aa'
const A1 = 'a1'
const A2 = 'a2'
const accounts = [
  accountFixture({ id: A1, display_name: 'Shop' }),
  accountFixture({ id: A2, display_name: 'Cafe', remote_account_id: 'remote-2' }),
]

const routes = [
  { path: '/compose/:postId', element: <ComposerRoute /> },
  { path: '/ai/new', element: <p>add a provider here</p> },
]

function generation(over: Partial<Generation> = {}): Generation {
  return {
    draft: {
      post: { kind: 'post', text: 'AI first', tags: ['ai'], link: null, media: [] },
      overrides: { [A1]: { text: 'AI for shop' }, [A2]: { text: 'AI for cafe' } },
    },
    generation_id: 'g1',
    model: 'model-a',
    notes: [],
    provider_id: 'prov-1',
    violations: {},
    usage: { input_tokens: 120, output_tokens: 80 },
    ...over,
  }
}

interface Setup {
  /** What `POST /ai/generate` answers; defaults to a good generation. */
  answer?: () => Response | Promise<Response>
  providers?: unknown[]
  presets?: 'ai' | 'none'
  post?: ReturnType<typeof postFixture>
  models?: ReturnType<typeof aiModelFixture>[]
}

function setup(opts: Setup = {}) {
  const s = mockPostsServer({ accounts, post: opts.post })
  const calls = { generate: [] as Record<string, unknown>[], models: 0 }
  const providers = opts.providers ?? [
    aiOwnerProviderFixture({
      id: 'prov-1',
      name: 'My AI',
      default_model: 'model-a',
      models: opts.models ?? [aiModelFixture({ id: 'model-a' })],
    }),
  ]
  server.use(
    http.get(`${API}/api/v1/ai/presets`, () =>
      opts.presets === 'none'
        ? HttpResponse.json({ code: 'not_found' }, { status: 404 })
        : HttpResponse.json([aiPresetFixture()]),
    ),
    http.get(`${API}/api/v1/ai/providers`, () => HttpResponse.json(providers)),
    http.get(`${API}/api/v1/ai/providers/:id/models`, () => {
      calls.models += 1
      return HttpResponse.json({
        models: [aiModelFixture({ id: 'model-a' }), aiModelFixture({ id: 'live-only', source: 'remote' })],
      })
    }),
    http.post(`${API}/api/v1/ai/generate`, async ({ request }) => {
      calls.generate.push((await request.json()) as Record<string, unknown>)
      if (opts.answer) return opts.answer()
      const targets = calls.generate[calls.generate.length - 1].targets as string[]
      const all = generation()
      return HttpResponse.json({
        ...all,
        draft: { ...all.draft, overrides: Object.fromEntries(targets.map((a) => [a, all.draft.overrides[a]])) },
      })
    }),
  )
  return { s, calls }
}

/** The shared post's text; each target tab has a text box of its own with the same label. */
const shared = () => document.getElementById('post-text') as HTMLTextAreaElement
const textbox = () => screen.findAllByLabelText('What do you want to say?').then(() => shared())
const panel = async () => within(await screen.findByRole('region', { name: 'Write with AI' }))
/** The text each override write carried, by account. */
function patchTexts(
  puts: { account?: string; body: Record<string, unknown> | null }[],
): Record<string, string | undefined> {
  const out: Record<string, string | undefined> = {}
  for (const p of puts) out[p.account ?? ''] = (p.body?.patch as { text?: string } | undefined)?.text
  return out
}
const problemBody =
  (status: number, code: string, detail?: string, headers: Record<string, string> = {}) =>
  () =>
    HttpResponse.json({ code, status, ...(detail ? { detail } : {}) }, { status, headers })

/** Opens a new post, picks both accounts in the composer, and opens the AI panel. */
async function open(user = userEvent.setup(), route = '/compose/new') {
  const view = renderRouted(routes, { route })
  await textbox()
  for (const name of ['Shop', 'Cafe']) {
    const boxes = await screen.findAllByRole('checkbox', { name })
    await user.click(boxes[0])
  }
  await user.click(await screen.findByRole('button', { name: 'Write with AI' }))
  return { user, view, ai: await panel() }
}

async function write(user: ReturnType<typeof userEvent.setup>, ai: Awaited<ReturnType<typeof panel>>, text: string) {
  fireEvent.change(ai.getByLabelText('What should the posts be about?'), { target: { value: text } })
  await user.click(ai.getByRole('button', { name: 'Write the posts' }))
}

describe('AiPanel', () => {
  it('generate fills each target and marks disclosure', async () => {
    const { s, calls } = setup()
    const { user, ai } = await open()
    await write(user, ai, 'Spring sale')
    await waitFor(() => {
      expect(shared()).toHaveValue('AI first')
    })
    expect(screen.getByRole('switch', { name: 'Say this was made with AI' })).toBeChecked()
    expect(calls.generate[0]).toMatchObject({
      mode: 'post',
      prompt: 'Spring sale',
      targets: [A1, A2],
      provider_id: 'prov-1',
      model: 'model-a',
    })
    expect(
      await ai.findByText('The draft is filled in. Read each account’s text before you publish.'),
    ).toBeInTheDocument()
    expect(ai.getByText('120 in, 80 out tokens')).toBeInTheDocument()

    await user.click(screen.getByRole('button', { name: 'Save draft' }))
    await waitFor(() => {
      expect(s.calls.creates).toHaveLength(1)
    })
    expect(s.calls.creates[0].body).toMatchObject({
      text: 'AI first',
      disclose_ai_generated: true,
      generation_id: 'g1',
    })
    await waitFor(() => {
      expect(s.calls.puts).toHaveLength(2)
    })
    const texts = patchTexts(s.calls.puts)
    expect(texts).toEqual({ [A1]: 'AI for shop', [A2]: 'AI for cafe' })
  })

  it('unsent targets keep their text', async () => {
    const { s, calls } = setup()
    const { user, ai } = await open()
    await user.type(await textbox(), 'my own words')
    await user.click(ai.getByRole('checkbox', { name: 'Cafe' }))
    await write(user, ai, 'Spring sale')
    // The confirmation lists who is kept as they are.
    const dialog = await screen.findByRole('alertdialog')
    expect(within(dialog).getByText('Replace the text for 1 account?')).toBeInTheDocument()
    expect(within(dialog).getByText(/Kept as they are: Cafe\./)).toBeInTheDocument()
    await user.click(within(dialog).getByRole('button', { name: 'Replace' }))
    expect(calls.generate[0].targets).toEqual([A1])

    await user.click(screen.getByRole('button', { name: 'Save draft' }))
    await waitFor(() => {
      expect(s.calls.puts.length).toBeGreaterThan(0)
    })
    const byAccount = patchTexts(s.calls.puts)
    expect(byAccount[A2]).toBe('my own words') // the one not sent still says what it said
    expect(s.calls.creates[0].body).toMatchObject({ text: 'AI first' })
  })

  it('generate asks before replacing typed text', async () => {
    setup()
    const { user, ai } = await open()
    await user.type(await textbox(), 'my own words')
    await write(user, ai, 'Spring sale')
    const dialog = await screen.findByRole('alertdialog')
    expect(within(dialog).getByText('Replace the text for 2 accounts?')).toBeInTheDocument()
    await user.click(within(dialog).getByRole('button', { name: 'Cancel' }))
    expect(shared()).toHaveValue('my own words')
    expect(ai.queryByRole('button', { name: 'Undo AI draft' })).toBeNull()
  })

  it('a target removed while the draft is written is left out, and the draft saves clean', async () => {
    let release: () => void = () => undefined
    const gate = new Promise<void>((resolve) => {
      release = resolve
    })
    const { s } = setup({
      answer: async () => {
        await gate
        return HttpResponse.json(generation())
      },
    })
    const { user, ai } = await open()
    await write(user, ai, 'Spring sale')
    // Cafe comes off the post in the composer's own picker while the draft is written.
    await user.click((await screen.findAllByRole('checkbox', { name: 'Cafe' }))[0])
    release()
    await waitFor(() => {
      expect(shared()).toHaveValue('AI first')
    })
    await user.click(screen.getByRole('button', { name: 'Save draft' }))
    await waitFor(() => {
      expect(s.calls.creates).toHaveLength(1)
    })
    expect(await screen.findByText('All changes saved.')).toBeInTheDocument()
    expect(Object.keys(patchTexts(s.calls.puts))).toEqual([A1])
  })

  it('does not ask when there is nothing to lose', async () => {
    setup()
    const { user, ai } = await open()
    await write(user, ai, 'Spring sale')
    await waitFor(() => {
      expect(shared()).toHaveValue('AI first')
    })
    expect(screen.queryByRole('alertdialog')).toBeNull()
  })

  it('undo restores what was there before', async () => {
    setup()
    const { user, ai } = await open()
    await user.type(await textbox(), 'my own words')
    await write(user, ai, 'Spring sale')
    await user.click(within(await screen.findByRole('alertdialog')).getByRole('button', { name: 'Replace' }))
    expect(shared()).toHaveValue('AI first')
    await user.click(await ai.findByRole('button', { name: 'Undo AI draft' }))
    expect(shared()).toHaveValue('my own words')
    expect(ai.queryByRole('button', { name: 'Undo AI draft' })).toBeNull()
    expect(screen.getByRole('switch', { name: 'Say this was made with AI' })).not.toBeChecked()
  })

  it('language is omitted by default and sent when chosen', async () => {
    const { calls } = setup()
    const { user, ai } = await open()
    await write(user, ai, 'One')
    await waitFor(() => {
      expect(calls.generate).toHaveLength(1)
    })
    expect(calls.generate[0]).not.toHaveProperty('language')
    expect(ai.getByText('Follows each account’s writing style, then your brand profile.')).toBeInTheDocument()

    await user.click(ai.getByRole('combobox', { name: 'Language' }))
    await user.click(await screen.findByRole('option', { name: 'français' }))
    await user.click(ai.getByRole('button', { name: 'Write the posts' }))
    await waitFor(() => {
      expect(calls.generate).toHaveLength(2)
    })
    expect(calls.generate[1]).toMatchObject({ language: 'fr' })
  })

  it('variants that break rules show their violations and fixes', async () => {
    setup({
      answer: () =>
        HttpResponse.json(
          generation({
            violations: {
              [A1]: [
                {
                  code: 'text_too_long',
                  path: 'text',
                  params: { actual: 301, max: 280 },
                  fix: { type: 'shorten_text', max: 280 },
                },
              ],
            } as never,
          }),
        ),
    })
    const { user, ai } = await open()
    await write(user, ai, 'Long one')
    expect(await ai.findByText('The text is 301 characters; this platform allows 280.')).toBeInTheDocument()
    expect(ai.getByRole('button', { name: 'Shorten the text to 280' })).toBeInTheDocument()
    // The draft is still filled so it can be fixed by hand.
    expect(shared()).toHaveValue('AI first')
  })

  it('the list of problems can be hidden once they are dealt with, and the undo stays', async () => {
    setup({
      answer: () =>
        HttpResponse.json(
          generation({
            violations: {
              [A1]: [{ code: 'text_too_long', path: 'text', params: { actual: 301, max: 280 } }],
            } as never,
          }),
        ),
    })
    const { user, ai } = await open()
    await write(user, ai, 'Long one')
    expect(await ai.findByText('The text is 301 characters; this platform allows 280.')).toBeInTheDocument()
    await user.click(ai.getByRole('button', { name: 'Hide this list' }))
    expect(ai.queryByText('The text is 301 characters; this platform allows 280.')).toBeNull()
    expect(ai.queryByRole('button', { name: 'Hide this list' })).toBeNull()
    expect(ai.getByRole('button', { name: 'Undo AI draft' })).toBeInTheDocument()
    expect(shared()).toHaveValue('AI first')
  })

  it('repair notes show through agentText', async () => {
    setup({
      answer: () =>
        HttpResponse.json(generation({ notes: [{ key: 'ai.repaired_text', en: 'One text was shortened to fit.' }] })),
    })
    const { user, ai } = await open()
    await write(user, ai, 'Note me')
    expect(await ai.findByText('One text was shortened to fit.')).toBeInTheDocument()
  })

  it('a failed generation leaves the draft as it was', async () => {
    setup({ answer: problemBody(502, 'ai_provider_failed', 'key_rejected') })
    const { user, ai } = await open()
    await user.type(await textbox(), 'my own words')
    await write(user, ai, 'Spring sale')
    expect(
      await ai.findByText('The provider refused the key. Check that it is copied whole and still active.'),
    ).toBeInTheDocument()
    expect(shared()).toHaveValue('my own words')
    expect(screen.queryByRole('alertdialog')).toBeNull()
    expect(screen.getByRole('switch', { name: 'Say this was made with AI' })).not.toBeChecked()
    expect(ai.queryByRole('button', { name: 'Undo AI draft' })).toBeNull()
  })

  it('provider failure shows the reason sentence and the wait', async () => {
    setup({ answer: problemBody(502, 'ai_provider_failed', 'rate_limited', { 'Retry-After': '12' }) })
    const { user, ai } = await open()
    await write(user, ai, 'Spring sale')
    expect(await ai.findByRole('alert')).toHaveTextContent(
      'The provider is limiting requests. Try again in 12 seconds.',
    )
  })

  it('our own rate limit shows the wait', async () => {
    setup({ answer: problemBody(429, 'rate_limited', undefined, { 'Retry-After': '30' }) })
    const { user, ai } = await open()
    await write(user, ai, 'Spring sale')
    expect(await ai.findByRole('alert')).toHaveTextContent(
      'You are using AI faster than allowed. Try again in 30 seconds.',
    )
  })

  it('request timeout shows its sentence', async () => {
    setup({ answer: problemBody(408, 'request_timeout') })
    const { user, ai } = await open()
    await write(user, ai, 'Spring sale')
    expect(await ai.findByText('The provider took too long. Try again, or choose a faster model.')).toBeInTheDocument()
  })

  it('a refused request shows the server violations', async () => {
    setup({
      answer: () =>
        HttpResponse.json(
          {
            code: 'validation_failed',
            violations: [
              {
                code: 'agent_rule',
                path: 'prompt',
                params: { message: { key: 'ai.prompt_too_long', en: 'The prompt is too long.' } },
              },
            ],
          },
          { status: 422 },
        ),
    })
    const { user, ai } = await open()
    await write(user, ai, 'x')
    expect(await ai.findByText('The prompt is too long.')).toBeInTheDocument()
  })

  it('ai_provider_required links the owner and tells a delegate to ask', async () => {
    setup({ providers: [] })
    const owner = await open()
    expect(owner.ai.getByRole('link', { name: 'Connect an AI provider' })).toHaveAttribute('href', '/ai/new')
    expect(owner.ai.queryByRole('button', { name: 'Write the posts' })).toBeNull()
  })

  it('a delegate is told to ask the owner, with no link to a page they cannot open', async () => {
    setup({ providers: [] })
    const user = userEvent.setup()
    renderRouted(routes, {
      route: '/compose/new',
      actAs: OWNER,
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture(OWNER, { level: 'edit' })],
    })
    await textbox()
    await user.click(await screen.findByRole('button', { name: 'Write with AI' }))
    const ai = await panel()
    expect(await ai.findByText('Ask the workspace owner to add an AI provider.')).toBeInTheDocument()
    expect(ai.queryByRole('link')).toBeNull()
  })

  it('a server that answers ai_provider_required shows the same message', async () => {
    setup({ answer: problemBody(409, 'ai_provider_required') })
    const { user, ai } = await open()
    await write(user, ai, 'Spring sale')
    expect(await ai.findByRole('link', { name: 'Connect an AI provider' })).toBeInTheDocument()
  })

  it('an edit delegate can generate with a provider they only see by name', async () => {
    const { calls } = setup({
      providers: [
        aiDelegateProviderFixture({ id: 'prov-1', name: 'Shared AI', models: [aiModelFixture({ id: 'model-a' })] }),
      ],
    })
    const user = userEvent.setup()
    renderRouted(routes, {
      route: '/compose/new',
      actAs: OWNER,
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture(OWNER, { level: 'edit' })],
    })
    await textbox()
    await user.click((await screen.findAllByRole('checkbox', { name: 'Shop' }))[0])
    await user.click(await screen.findByRole('button', { name: 'Write with AI' }))
    const ai = await panel()
    await write(user, ai, 'Spring sale')
    await waitFor(() => {
      expect(calls.generate).toHaveLength(1)
    })
  })

  it('other models can be chosen with a warning', async () => {
    const { calls } = setup({
      models: [aiModelFixture({ id: 'writer-1' }), aiModelFixture({ id: 'embed-1', kind: 'other' })],
    })
    const { user, ai } = await open()
    await user.click(ai.getByRole('combobox', { name: 'Model' }))
    const options = screen.getAllByRole('option').map((o) => o.textContent)
    expect(options).toContain('embed-1 (Probably not for writing posts)')
    await user.click(screen.getByRole('option', { name: /embed-1/ }))
    expect(await ai.findByText('This model may not write text; generation may fail.')).toBeInTheDocument()
    await write(user, ai, 'Try it')
    await waitFor(() => {
      expect(calls.generate[0]).toMatchObject({ model: 'embed-1' })
    })
  })

  it('opening the panel loads no live model list', async () => {
    const { calls } = setup()
    const { user, ai } = await open()
    await screen.findByRole('combobox', { name: 'Model' })
    expect(calls.models).toBe(0)
    await user.click(ai.getByRole('button', { name: 'Show all models' }))
    await waitFor(() => {
      expect(calls.models).toBe(1)
    })
    await user.click(await ai.findByRole('combobox', { name: 'Model' }))
    expect(screen.getAllByRole('option').map((o) => o.textContent)).toContain('live-only')
  })

  it('a provider with no models of its own lists the service’s at once, and a model must be chosen', async () => {
    const { calls } = setup({
      providers: [aiOwnerProviderFixture({ id: 'prov-1', name: 'Router', default_model: null, models: [] })],
    })
    const { user, ai } = await open()
    await user.type(ai.getByLabelText('What should the posts be about?'), 'Spring sale')
    expect(await ai.findByText('Choose a model.')).toBeInTheDocument()
    expect(calls.models).toBe(1)
    expect(ai.getByRole('button', { name: 'Write the posts' })).toBeDisabled()
    expect(ai.queryByRole('button', { name: 'Show all models' })).toBeNull()
    await user.click(ai.getByRole('combobox', { name: 'Model' }))
    expect(screen.queryByRole('option', { name: 'Provider default' })).toBeNull()
    await user.click(await screen.findByRole('option', { name: 'live-only' }))
    await user.click(ai.getByRole('button', { name: 'Write the posts' }))
    await waitFor(() => {
      expect(calls.generate[0]).toMatchObject({ model: 'live-only' })
    })
  })

  it('a service without a listing offers no button to show all models', async () => {
    setup({ providers: [aiOwnerProviderFixture({ id: 'prov-1', lists_models: false })] })
    const { ai } = await open()
    expect(await ai.findByRole('combobox', { name: 'Model' })).toBeInTheDocument()
    expect(ai.queryByRole('button', { name: 'Show all models' })).toBeNull()
  })

  it('with no default, no models and no listing it says who can fix it', async () => {
    const { calls } = setup({
      providers: [
        aiOwnerProviderFixture({ id: 'prov-1', name: 'Plain', default_model: null, models: [], lists_models: false }),
      ],
    })
    const { user, ai } = await open()
    await user.type(ai.getByLabelText('What should the posts be about?'), 'Spring sale')
    expect(
      await ai.findByText('Plain has no default model. The owner can set one under AI providers.'),
    ).toBeInTheDocument()
    expect(calls.models).toBe(0)
  })

  it('the drawer on a narrow screen says what the panel does once', async () => {
    Object.defineProperty(window, 'matchMedia', {
      configurable: true,
      value: () => ({ matches: false, addEventListener: () => undefined, removeEventListener: () => undefined }),
    })
    try {
      setup()
      const user = userEvent.setup()
      renderRouted(routes, { route: '/compose/new' })
      await user.click(await screen.findByRole('button', { name: 'Write with AI' }))
      const drawer = await screen.findByRole('dialog', { name: 'Write with AI' })
      expect(within(drawer).getAllByText(/^Describe the post\. AI writes/)).toHaveLength(1)
      expect(drawer).toHaveAccessibleDescription(/^Describe the post\. AI writes/)
    } finally {
      Reflect.deleteProperty(window, 'matchMedia')
    }
  })

  it('images warning when the model ignores images', async () => {
    setup({
      post: postFixture({ id: 'p1', targets: [A1], media: [{ media_id: 'm1', position: 0, alt_text: null }] }),
      models: [aiModelFixture({ id: 'model-a', images: false })],
    })
    server.use(
      http.get(`${API}/api/v1/media/m1`, () =>
        HttpResponse.json({
          id: 'm1',
          kind: 'image',
          status: 'ready',
          bytes: 10,
          has_thumbnail: false,
          original_filename: 'cat.png',
          created_at: '2030-01-01T00:00:00Z',
        }),
      ),
    )
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/p1' })
    await user.click(await screen.findByRole('button', { name: 'Write with AI' }))
    const ai = await panel()
    expect(await ai.findByRole('checkbox', { name: 'cat.png' })).toBeChecked()
    expect(await ai.findByText('Ignores images')).toBeInTheDocument()
    // Taking the file off the request takes the warning away.
    await user.click(ai.getByRole('checkbox', { name: 'cat.png' }))
    expect(ai.queryByText('Ignores images')).toBeNull()
  })

  it('files that are not ready are not sent', async () => {
    const { calls } = setup({
      post: postFixture({
        id: 'p1',
        targets: [A1],
        media: [
          { media_id: 'm1', position: 0, alt_text: null },
          { media_id: 'm2', position: 1, alt_text: null },
        ],
      }),
    })
    server.use(
      http.get(`${API}/api/v1/media/:id`, ({ params }) =>
        HttpResponse.json({
          id: params.id,
          kind: 'image',
          status: params.id === 'm1' ? 'ready' : 'processing',
          bytes: 10,
          has_thumbnail: false,
          original_filename: `${String(params.id)}.png`,
          created_at: '2030-01-01T00:00:00Z',
        }),
      ),
    )
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/p1' })
    await user.click(await screen.findByRole('button', { name: 'Write with AI' }))
    const ai = await panel()
    expect(await ai.findByRole('checkbox', { name: 'm2.png' })).toBeDisabled()
    expect(ai.getByText('Not ready yet')).toBeInTheDocument()
    await write(user, ai, 'With a picture')
    await waitFor(() => {
      expect(calls.generate).toHaveLength(1)
    })
    expect(calls.generate[0]).toMatchObject({ media_ids: ['m1'] })
  })

  it('limits disable generate with the reason', async () => {
    setup()
    const { user, ai } = await open()
    const button = ai.getByRole('button', { name: 'Write the posts' })
    expect(button).toBeDisabled()
    expect(ai.getByText('Describe what the post should say.')).toBeInTheDocument()

    fireEvent.change(ai.getByLabelText('What should the posts be about?'), { target: { value: 'x'.repeat(8001) } })
    expect(button).toBeDisabled()
    expect(ai.getByText('The description is 1 characters over the 8,000 limit.')).toBeInTheDocument()
    expect(ai.getByText('8,001 / 8,000')).toBeInTheDocument()

    fireEvent.change(ai.getByLabelText('What should the posts be about?'), { target: { value: 'fine' } })
    expect(button).toBeEnabled()
    await user.click(ai.getByRole('checkbox', { name: 'Shop' }))
    await user.click(ai.getByRole('checkbox', { name: 'Cafe' }))
    expect(button).toBeDisabled()
    expect(ai.getByText('Choose at least one account.')).toBeInTheDocument()
  })

  it('a link that is not an address stops generate', async () => {
    setup()
    const { ai } = await open()
    fireEvent.change(screen.getByLabelText('Link (optional)'), { target: { value: 'not a url' } })
    fireEvent.change(ai.getByLabelText('What should the posts be about?'), { target: { value: 'fine' } })
    expect(ai.getByRole('button', { name: 'Write the posts' })).toBeDisabled()
    expect(ai.getByText('The link on the post is not a valid address.')).toBeInTheDocument()
  })

  it('the prompt counts code points the way the server does', async () => {
    setup()
    const { ai } = await open()
    fireEvent.change(ai.getByLabelText('What should the posts be about?'), { target: { value: '😀'.repeat(3) } })
    expect(ai.getByText('3 / 8,000')).toBeInTheDocument()
  })

  it('generate cannot be sent twice while pending', async () => {
    const { calls } = setup({
      answer: async () => {
        await delay(150)
        return HttpResponse.json(generation())
      },
    })
    const { user, ai } = await open()
    fireEvent.change(ai.getByLabelText('What should the posts be about?'), { target: { value: 'slow' } })
    const button = ai.getByRole('button', { name: 'Write the posts' })
    await user.click(button)
    expect(await ai.findByRole('button', { name: 'Writing…' })).toBeDisabled()
    fireEvent.click(ai.getByRole('button', { name: 'Writing…' }))
    await waitFor(() => {
      expect(shared()).toHaveValue('AI first')
    })
    expect(calls.generate).toHaveLength(1)
  })

  it('the editor stays usable while a generation runs', async () => {
    let release: () => void = () => undefined
    const gate = new Promise<void>((resolve) => {
      release = resolve
    })
    setup({
      answer: async () => {
        await gate
        return HttpResponse.json(generation())
      },
    })
    const { user, ai } = await open()
    fireEvent.change(ai.getByLabelText('What should the posts be about?'), { target: { value: 'slow' } })
    await user.click(ai.getByRole('button', { name: 'Write the posts' }))
    await ai.findByRole('button', { name: 'Writing…' })
    await user.type(shared(), 'typing meanwhile')
    expect(shared()).toHaveValue('typing meanwhile')
    // The answer then asks before it replaces what was typed meanwhile.
    release()
    expect(await screen.findByRole('alertdialog')).toBeInTheDocument()
    expect(shared()).toHaveValue('typing meanwhile')
  })

  it('view level sees no panel', async () => {
    setup()
    renderRouted(routes, {
      route: '/compose/new',
      actAs: OWNER,
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture(OWNER, { level: 'view' })],
    })
    await textbox()
    expect(screen.queryByRole('button', { name: 'Write with AI' })).toBeNull()
  })

  it('no panel without AI on the server', async () => {
    setup({ presets: 'none' })
    renderRouted(routes, { route: '/compose/new' })
    await textbox()
    await screen.findAllByRole('checkbox', { name: 'Shop' })
    expect(screen.queryByRole('button', { name: 'Write with AI' })).toBeNull()
  })

  describe.each(['ltr', 'rtl'] as const)('in %s', (dir) => {
    beforeEach(() => {
      document.documentElement.dir = dir
    })
    afterEach(() => {
      document.documentElement.dir = 'ltr'
    })

    it('keeps what people write in their own direction', async () => {
      setup()
      const { user, ai } = await open()
      expect(ai.getByLabelText('What should the posts be about?')).toHaveAttribute('dir', 'auto')
      await write(user, ai, 'مرحبا')
      await waitFor(() => {
        expect(shared()).toHaveValue('AI first')
      })
      expect(shared()).toHaveAttribute('dir', 'auto')
    })
  })
})

describe('generation_id on save', () => {
  it('is sent on create and on the first patch after generating, and not again', async () => {
    const { s } = setup({ post: postFixture({ id: 'p1', targets: [A1], text: 'old text' }) })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/p1' })
    await user.click(await screen.findByRole('button', { name: 'Write with AI' }))
    const ai = await panel()
    await write(user, ai, 'Spring sale')
    await user.click(within(await screen.findByRole('alertdialog')).getByRole('button', { name: 'Replace' }))
    await user.click(screen.getByRole('button', { name: 'Save draft' }))
    await waitFor(() => {
      expect(s.calls.patches).toHaveLength(1)
    })
    expect(s.calls.patches[0].body).toMatchObject({ text: 'AI first', generation_id: 'g1' })

    await user.type(shared(), '!')
    await user.click(screen.getByRole('button', { name: 'Save draft' }))
    await waitFor(() => {
      expect(s.calls.patches).toHaveLength(2)
    })
    expect(s.calls.patches[1].body).not.toHaveProperty('generation_id')
  })
})

describe('useAiGenerate', () => {
  function Probe({ onResult }: { onResult: (g: Generation | null) => void }) {
    const composer = useComposer()
    const ai = useAiGenerate()
    return (
      <>
        <button
          onClick={() => {
            void ai
              .generate({ mode: 'post', prompt: 'x', targets: [A1], provider_id: 'prov-1', media_ids: [] })
              .then(onResult)
          }}
        >
          go
        </button>
        <button
          onClick={() => {
            composer.dispatch({ type: 'load', post: postFixture({ id: 'p9' }), etag: '"v1"' })
          }}
        >
          reload
        </button>
      </>
    )
  }

  it('drops a result for a draft the server replaced meanwhile', async () => {
    setup({
      answer: async () => {
        await delay(100)
        return HttpResponse.json(generation())
      },
    })
    const seen = vi.fn()
    renderApp(
      <ComposerProvider>
        <Probe onResult={seen} />
      </ComposerProvider>,
    )
    await userEvent.click(await screen.findByRole('button', { name: 'go' }))
    await userEvent.click(screen.getByRole('button', { name: 'reload' }))
    await waitFor(() => {
      expect(seen).toHaveBeenCalledWith(null)
    })
  })

  it('Replace does nothing once the server replaced the draft behind the question', async () => {
    setup()
    function Reload() {
      const composer = useComposer()
      return (
        <>
          <button
            onClick={() => {
              composer.dispatch({
                type: 'load',
                post: postFixture({ id: 'p1', text: 'theirs', targets: [A1], version: 2 }),
                etag: '"v2"',
              })
            }}
          >
            reload
          </button>
          <p data-testid="text">{composer.state.base.text}</p>
        </>
      )
    }
    const user = userEvent.setup()
    renderApp(
      <ComposerProvider initial={{ post: postFixture({ id: 'p1', text: 'mine', targets: [A1] }), etag: '"v1"' }}>
        <AiPanel onFix={() => undefined} initiallyOpen />
        <Reload />
      </ComposerProvider>,
    )
    const ai = await panel()
    await waitFor(() => {
      expect(ai.getByRole('checkbox', { name: 'Shop' })).toBeChecked()
    })
    await write(user, ai, 'Spring sale')
    const dialog = await screen.findByRole('alertdialog')
    // The modal covers the page; a reload from elsewhere (a conflict, a publish) still lands under it.
    fireEvent.click(screen.getByRole('button', { name: 'reload', hidden: true }))
    await user.click(within(dialog).getByRole('button', { name: 'Replace' }))
    expect(screen.getByTestId('text')).toHaveTextContent('theirs')
  })

  it('answers the result when nothing replaced the draft', async () => {
    setup()
    const seen = vi.fn()
    renderApp(
      <ComposerProvider>
        <Probe onResult={seen} />
      </ComposerProvider>,
    )
    await act(async () => {
      ;(await screen.findByRole('button', { name: 'go' })).click()
    })
    await waitFor(() => {
      expect(seen).toHaveBeenCalledWith(expect.objectContaining({ generation_id: 'g1' }))
    })
  })
})
