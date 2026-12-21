import { fireEvent, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { ComposerRoute } from '@/features/compose/ComposerPage'
import { aiModelFixture, aiOwnerProviderFixture, aiPresetFixture } from '@/test/aiFixtures'
import { accountFixture, API, delegatedWorkspaceFixture, ownWorkspaceFixture, postFixture } from '@/test/fixtures'
import { mockPostsServer } from '@/test/postsServer'
import { renderRouted } from '@/test/render'
import { server } from '@/test/server'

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

const shared = () => document.getElementById('post-text') as HTMLTextAreaElement
const here = (router: { state: { location: { pathname: string; search: string } } }) =>
  `${router.state.location.pathname}${router.state.location.search}`
const modeSwitch = (name: 'Write it myself' | 'Let AI write it') => screen.findByRole('button', { name })

function setup(opts: { providers?: unknown[]; presets?: 'ai' | 'none'; post?: ReturnType<typeof postFixture> } = {}) {
  const s = mockPostsServer({ accounts, post: opts.post })
  const calls = { generate: [] as Record<string, unknown>[] }
  server.use(
    http.get(`${API}/api/v1/ai/presets`, () =>
      opts.presets === 'none'
        ? HttpResponse.json({ code: 'not_found' }, { status: 404 })
        : HttpResponse.json([aiPresetFixture()]),
    ),
    http.get(`${API}/api/v1/ai/providers`, () =>
      HttpResponse.json(
        opts.providers ?? [
          aiOwnerProviderFixture({
            id: 'prov-1',
            default_model: 'model-a',
            models: [aiModelFixture({ id: 'model-a' })],
          }),
        ],
      ),
    ),
    http.post(`${API}/api/v1/ai/generate`, async ({ request }) => {
      const body = (await request.json()) as { targets: string[] }
      calls.generate.push(body)
      if (calls.generate.length === 1 && failFirst.value) {
        failFirst.value = false
        return HttpResponse.json({ code: 'ai_provider_failed', detail: 'timeout' }, { status: 502 })
      }
      return HttpResponse.json({
        draft: {
          post: { kind: 'post', text: 'AI first', tags: ['ai'], link: null, media: [] },
          overrides: Object.fromEntries(body.targets.map((a) => [a, { text: `AI for ${a}` }])),
        },
        generation_id: 'g1',
        model: 'model-a',
        notes: [],
        provider_id: 'prov-1',
        violations: {},
      })
    }),
  )
  return { s, calls }
}
const failFirst = { value: false }

async function pickBoth(user: ReturnType<typeof userEvent.setup>) {
  for (const name of ['Shop', 'Cafe']) await user.click((await screen.findAllByRole('checkbox', { name }))[0])
}

async function writePrompt(user: ReturnType<typeof userEvent.setup>, text = 'Spring sale') {
  fireEvent.change(await screen.findByLabelText('What should the posts be about?'), { target: { value: text } })
  await user.click(screen.getByRole('button', { name: 'Write the posts' }))
}

beforeEach(() => {
  failFirst.value = false
})

describe('RandomMode', () => {
  it('random mode generates and lands in the editor', async () => {
    const { calls } = setup()
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/compose/new?mode=ai' })
    // Only the prompt, files, and targets: no editor yet.
    await pickBoth(user)
    expect(screen.queryByLabelText('What do you want to say?')).toBeNull()
    expect(screen.queryByRole('region', { name: 'Write with AI' })).toBeNull()
    await writePrompt(user)

    await waitFor(() => {
      expect(shared()).toHaveValue('AI first')
    })
    expect(calls.generate[0]).toMatchObject({
      mode: 'post',
      targets: [A1, A2],
      provider_id: 'prov-1',
      model: 'model-a',
    })
    expect(here(router)).toBe('/compose/new') // controlled mode again
    expect(screen.getByRole('switch', { name: 'Say this was made with AI' })).toBeChecked()
    // The result stays in view in the panel, with its undo.
    const panel = within(await screen.findByRole('region', { name: 'Write with AI' }))
    expect(await panel.findByRole('button', { name: 'Undo AI draft' })).toBeInTheDocument()
    expect(panel.getByText('The draft is filled in. Read each account’s text before you publish.')).toBeInTheDocument()
    // So does what was asked for, to change and write again.
    expect(panel.getByLabelText('What should the posts be about?')).toHaveValue(calls.generate[0].prompt as string)
    expect(panel.queryByText('Describe what the post should say.')).toBeNull()
  })

  it('the draft it makes can be saved like any other', async () => {
    const { s } = setup()
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/new?mode=ai' })
    await pickBoth(user)
    await writePrompt(user)
    await waitFor(() => {
      expect(shared()).toHaveValue('AI first')
    })
    await user.click(screen.getByRole('button', { name: 'Save draft' }))
    await waitFor(() => {
      expect(s.calls.creates).toHaveLength(1)
    })
    expect(s.calls.creates[0].body).toMatchObject({
      text: 'AI first',
      generation_id: 'g1',
      disclose_ai_generated: true,
    })
  })

  it('switching with unsaved text asks once and generate does not ask again', async () => {
    setup()
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/new' })
    await user.type((await screen.findAllByLabelText('What do you want to say?'))[0], 'my own words')
    await user.click(await modeSwitch('Let AI write it'))
    const dialog = await screen.findByRole('alertdialog')
    expect(within(dialog).getByText('Let AI write it?')).toBeInTheDocument()
    await user.click(within(dialog).getByRole('button', { name: 'Switch' }))

    await pickBoth(user)
    await writePrompt(user)
    await waitFor(() => {
      expect(shared()).toHaveValue('AI first')
    })
    expect(screen.queryByRole('alertdialog')).toBeNull()
  })

  it('canceling the question stays in the editor with the text', async () => {
    setup()
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/compose/new' })
    await user.type((await screen.findAllByLabelText('What do you want to say?'))[0], 'my own words')
    await user.click(await modeSwitch('Let AI write it'))
    await user.click(within(await screen.findByRole('alertdialog')).getByRole('button', { name: 'Cancel' }))
    expect(here(router)).toBe('/compose/new')
    expect(shared()).toHaveValue('my own words')
  })

  it('an empty draft switches without asking, and back again', async () => {
    setup()
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/compose/new' })
    await user.click(await modeSwitch('Let AI write it'))
    expect(screen.queryByRole('alertdialog')).toBeNull()
    await waitFor(() => {
      expect(here(router)).toBe('/compose/new?mode=ai')
    })
    await user.click(await modeSwitch('Write it myself'))
    await waitFor(() => {
      expect(here(router)).toBe('/compose/new')
    })
  })

  it('mode lives in the URL for a new and a saved post', async () => {
    setup({ post: postFixture({ id: 'p1', text: '' }) })
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/compose/p1' })
    await user.click(await modeSwitch('Let AI write it'))
    await waitFor(() => {
      expect(here(router)).toBe('/compose/p1?mode=ai')
    })
    expect(screen.queryByLabelText('What do you want to say?')).toBeNull()
  })

  it('the mode survives the first save', async () => {
    setup()
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/compose/new?mode=ai' })
    await pickBoth(user)
    await user.click(await screen.findByRole('button', { name: 'Save draft' }))
    await waitFor(() => {
      expect(here(router)).toBe('/compose/p-new?mode=ai')
    })
    // Still the random-mode screen, with the targets it had.
    expect(await screen.findByLabelText('What should the posts be about?')).toBeInTheDocument()
  })

  it('a failed generation stays in random mode and says why', async () => {
    failFirst.value = true
    setup()
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/compose/new?mode=ai' })
    await pickBoth(user)
    await writePrompt(user)
    expect(
      await screen.findByText('The provider took too long to answer. Try again, or choose a faster model.'),
    ).toBeInTheDocument()
    expect(here(router)).toBe('/compose/new?mode=ai')
    // Try again from the same screen.
    await user.click(screen.getByRole('button', { name: 'Write the posts' }))
    await waitFor(() => {
      expect(shared()).toHaveValue('AI first')
    })
  })

  it('generate is off with the reason until there is a prompt and a target', async () => {
    setup()
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/new?mode=ai' })
    const button = await screen.findByRole('button', { name: 'Write the posts' })
    expect(button).toBeDisabled()
    expect(screen.getByText('Describe what the post should say.')).toBeInTheDocument()
    fireEvent.change(screen.getByLabelText('What should the posts be about?'), { target: { value: 'fine' } })
    expect(button).toBeDisabled()
    expect(screen.getByText('Choose at least one account.')).toBeInTheDocument()
    await pickBoth(user)
    expect(button).toBeEnabled()
  })

  it('no provider shows the required message instead of the switch', async () => {
    setup({ providers: [] })
    renderRouted(routes, { route: '/compose/new?mode=ai' })
    expect(await screen.findByRole('link', { name: 'Connect an AI provider' })).toHaveAttribute('href', '/ai/new')
    expect(screen.queryByRole('button', { name: 'Let AI write it' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Write it myself' })).toBeNull()
  })

  it('providers that cannot be read still leave a way back to the editor', async () => {
    setup()
    server.use(http.get(`${API}/api/v1/ai/providers`, () => HttpResponse.json({ code: 'internal' }, { status: 500 })))
    const user = userEvent.setup()
    const { router } = renderRouted(routes, { route: '/compose/new?mode=ai' })
    await user.click(await modeSwitch('Write it myself'))
    await waitFor(() => {
      expect(here(router)).toBe('/compose/new')
    })
    expect((await screen.findAllByLabelText('What do you want to say?')).length).toBeGreaterThan(0)
  })

  it('switching asks about saved text too, not only unsaved text', async () => {
    setup({ post: postFixture({ id: 'p1', text: 'saved words' }) })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/p1' })
    await user.click(await modeSwitch('Let AI write it'))
    expect(await screen.findByRole('alertdialog')).toBeInTheDocument()
  })

  it('an old random result does not come back after a round trip through random mode', async () => {
    setup()
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/new?mode=ai' })
    await pickBoth(user)
    await writePrompt(user)
    const done = 'The draft is filled in. Read each account’s text before you publish.'
    expect(await screen.findByText(done)).toBeInTheDocument()

    await user.click(await modeSwitch('Let AI write it'))
    await user.click(within(await screen.findByRole('alertdialog')).getByRole('button', { name: 'Switch' }))
    await user.click(await modeSwitch('Write it myself'))
    await screen.findAllByLabelText('What do you want to say?')
    expect(screen.queryByText(done)).toBeNull()
  })

  it('no provider hides the switch in the editor too', async () => {
    setup({ providers: [] })
    renderRouted(routes, { route: '/compose/new' })
    await screen.findAllByLabelText('What do you want to say?')
    await screen.findByRole('button', { name: 'Write with AI' })
    expect(screen.queryByRole('button', { name: 'Let AI write it' })).toBeNull()
  })

  it('without AI on the server the switch is absent and mode=ai is ignored', async () => {
    setup({ presets: 'none' })
    renderRouted(routes, { route: '/compose/new?mode=ai' })
    expect((await screen.findAllByLabelText('What do you want to say?')).length).toBeGreaterThan(0)
    expect(screen.queryByRole('button', { name: 'Let AI write it' })).toBeNull()
    expect(screen.queryByLabelText('What should the posts be about?')).toBeNull()
  })

  it('a view delegate gets neither the switch nor the mode', async () => {
    setup()
    renderRouted(routes, {
      route: '/compose/new?mode=ai',
      actAs: OWNER,
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture(OWNER, { level: 'view' })],
    })
    expect((await screen.findAllByLabelText('What do you want to say?')).length).toBeGreaterThan(0)
    expect(screen.queryByRole('button', { name: 'Let AI write it' })).toBeNull()
    expect(screen.queryByLabelText('What should the posts be about?')).toBeNull()
  })

  describe.each(['ltr', 'rtl'] as const)('in %s', (dir) => {
    beforeEach(() => {
      document.documentElement.dir = dir
    })
    afterEach(() => {
      document.documentElement.dir = 'ltr'
    })

    it('keeps the prompt in its own direction', async () => {
      setup()
      renderRouted(routes, { route: '/compose/new?mode=ai' })
      expect(await screen.findByLabelText('What should the posts be about?')).toHaveAttribute('dir', 'auto')
    })
  })
})
