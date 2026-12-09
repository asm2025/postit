import { act, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { ComposerRoute } from '@/features/compose/ComposerPage'
import { DraftsPage } from '@/features/compose/DraftsPage'
import email from '@/i18n/en-US/email.json'
import { delegatedWorkspaceFixture, ownWorkspaceFixture } from '@/test/fixtures'
import { renderRouted } from '@/test/render'
import type { EmailDocument } from './blocks'
import { documentFixture, emailPost, mockEmailServer } from './emailServer'

const routes = [
  { path: '/compose', element: <DraftsPage /> },
  { path: '/compose/:postId', element: <ComposerRoute /> },
]

function open(opts: Parameters<typeof mockEmailServer>[0] = {}, render: Parameters<typeof renderRouted>[1] = {}) {
  const s = mockEmailServer({ post: emailPost(documentFixture()), ...opts })
  const user = userEvent.setup()
  const view = renderRouted(routes, { route: '/compose/p1', ...render })
  return { s, user, ...view }
}

const blockList = () => screen.findByRole('list', { name: 'Email blocks' })
/** The blocks on screen, top to bottom. */
const blocks = async () => within(await blockList()).getAllByRole('listitem', { name: /^Block \d+/ })
const block = async (n: number) => (await blocks())[n - 1]
const save = () => screen.getByRole('button', { name: 'Save draft' })
const publish = () => screen.getByRole('button', { name: /^(Publish|Save and publish)$/ })

async function addBlock(user: ReturnType<typeof userEvent.setup>, type: string) {
  await user.click(await screen.findByRole('button', { name: 'Add block' }))
  await user.click(await screen.findByRole('menuitem', { name: type }))
}

/** The document the last save wrote into the newsletter's override. */
function savedDocument(s: ReturnType<typeof mockEmailServer>): EmailDocument {
  const put = s.posts.calls.puts.at(-1)
  expect(put?.account).toBe('a3')
  return (put?.body as { patch: { email: EmailDocument } }).patch.email
}

describe('EmailEditor', () => {
  it('new email starts with a heading and a text block', async () => {
    open({ post: emailPost(null) })

    const shown = await blocks()
    expect(shown.map((b) => b.getAttribute('aria-label'))).toEqual(['Block 1: Heading', 'Block 2: Text'])
    expect(screen.getByLabelText(/^Subject/)).toHaveValue('')
  })

  it('the first edit stores the whole document', async () => {
    const { s, user } = open({ post: emailPost(null) })

    await user.type(await screen.findByLabelText(/^Subject/), 'Hello')
    await user.click(save())

    await waitFor(() => {
      expect(s.posts.calls.puts).toHaveLength(1)
    })
    expect(savedDocument(s)).toEqual({
      subject: 'Hello',
      preheader: null,
      language: 'en-US',
      blocks: [
        { type: 'heading', level: 'h1', text: '' },
        { type: 'text', text: '' },
      ],
    })
  })

  it('default language comes from the brand profile', async () => {
    const { s, user } = open({ post: emailPost(null), brandLanguage: 'en-US' })

    await user.type(await screen.findByLabelText(/^Subject/), 'Hi')
    await user.click(save())

    await waitFor(() => {
      expect(s.posts.calls.puts).toHaveLength(1)
    })
    expect(savedDocument(s).language).toBe('en-US')
  })

  it('the language select is hidden with one language', async () => {
    open()

    await blockList()
    expect(screen.queryByRole('combobox', { name: 'Language' })).toBeNull()
  })

  it('add, edit, move, and remove blocks', async () => {
    const { s, user } = open()

    await addBlock(user, 'Text')
    const added = await block(3)
    await user.type(within(added).getByLabelText('Paragraph'), 'More')
    await user.click(within(added).getByRole('button', { name: 'Move up' }))
    expect((await blocks()).map((b) => b.getAttribute('aria-label'))).toEqual([
      'Block 1: Heading',
      'Block 2: Text',
      'Block 3: Text',
    ])
    expect(within(await block(2)).getByLabelText('Paragraph')).toHaveValue('More')
    await user.click(within(await block(1)).getByRole('button', { name: 'Remove' }))
    await addBlock(user, 'Divider')
    await user.click(save())

    await waitFor(() => {
      expect(s.posts.calls.puts).toHaveLength(1)
    })
    expect(savedDocument(s).blocks).toEqual([
      { type: 'text', text: 'More' },
      { type: 'text', text: 'Our sale starts today.' },
      { type: 'divider' },
    ])
  })

  it('Move down moves a block, and focus stays on a move button that still works', async () => {
    const { user } = open()

    await user.click(within(await block(1)).getByRole('button', { name: 'Move down' }))
    expect((await blocks()).map((b) => b.getAttribute('aria-label'))).toEqual(['Block 1: Text', 'Block 2: Heading'])
    // The heading is last now: its Move down is disabled, so focus is on its Move up.
    const heading = await block(2)
    expect(within(heading).getByRole('button', { name: 'Move down' })).toBeDisabled()
    expect(within(heading).getByRole('button', { name: 'Move up' })).toHaveFocus()

    await user.click(within(heading).getByRole('button', { name: 'Move up' }))
    const first = await block(1)
    expect(first).toHaveAttribute('aria-label', 'Block 1: Heading')
    expect(within(first).getByRole('button', { name: 'Move down' })).toHaveFocus()
  })

  it('image block needs an asset and alt text', async () => {
    const { s, user } = open()

    await addBlock(user, 'Image')
    const image = await block(3)
    expect(within(image).getByText(/Unfinished/)).toBeInTheDocument()
    await user.click(within(image).getByRole('button', { name: 'Pick an image' }))
    const dialog = await screen.findByRole('dialog')
    await user.click(await within(dialog).findByRole('button', { name: 'cat.png' }))
    await user.click(within(dialog).getByRole('button', { name: 'Use 1 file' }))
    // An image without words for those who cannot see it is still unfinished.
    expect(within(await block(3)).getByText(/Unfinished/)).toBeInTheDocument()
    expect(save()).toBeDisabled()

    await user.type(within(await block(3)).getByLabelText(/^Alt text/), 'A cat')
    expect(within(await block(3)).queryByText(/Unfinished/)).toBeNull()
    await user.click(save())

    await waitFor(() => {
      expect(s.posts.calls.puts).toHaveLength(1)
    })
    expect(savedDocument(s).blocks[2]).toEqual({ type: 'image', asset: 'm1', alt: 'A cat' })
  })

  it('merge field inserts with a fallback', async () => {
    const { user } = open()

    const text = within(await block(2)).getByLabelText('Paragraph')
    await user.clear(text)
    await user.type(text, 'Hi ')
    await user.click(within(await block(2)).getByRole('button', { name: 'Insert merge field' }))
    // Custom fields seen on the workspace's contacts are offered beside the standard ones.
    expect(await screen.findByRole('button', { name: 'company' })).toBeInTheDocument()
    await user.type(screen.getByLabelText('Fallback (optional)'), 'there')
    await user.click(screen.getByRole('button', { name: 'First name' }))

    expect(within(await block(2)).getByLabelText('Paragraph')).toHaveValue('Hi {{first_name|there}}')
  })

  it('raw HTML block is under Advanced and warns', async () => {
    const { s, user } = open()

    await user.click(await screen.findByRole('button', { name: 'Add block' }))
    const menu = await screen.findByRole('menu')
    expect(within(menu).getByText('Advanced')).toBeInTheDocument()
    const items = within(menu)
      .getAllByRole('menuitem')
      .map((i) => i.textContent)
    expect(items.at(-1)).toBe('Raw HTML')
    await user.click(within(menu).getByRole('menuitem', { name: 'Raw HTML' }))

    const html = await block(3)
    expect(
      within(html).getByText(
        'Scripts, forms, frames, and unsafe links are removed when the email is sent. Merge fields work in text, not in links or styles.',
      ),
    ).toBeInTheDocument()
    const source = within(html).getByLabelText('HTML')
    expect(source).toHaveClass('font-mono')
    await user.type(source, '<p>Hi</p>')
    expect(within(html).getByText('9 / 102,400')).toBeInTheDocument()
    await user.click(save())

    await waitFor(() => {
      expect(s.posts.calls.puts).toHaveLength(1)
    })
    expect(savedDocument(s).blocks[2]).toEqual({ type: 'html', html: '<p>Hi</p>' })
  })

  it("document is stored in the target's override", async () => {
    const { s, user } = open({ post: emailPost(documentFixture(), { open_tracking: false, lists: ['l1'] }) })

    const subject = await screen.findByLabelText(/^Subject/)
    expect(subject).toHaveValue('Spring sale')
    await user.type(subject, '!')
    await user.type(screen.getByLabelText(/^Preview text/), 'Only this week')
    await user.click(save())

    await waitFor(() => {
      expect(s.posts.calls.puts).toHaveLength(1)
    })
    expect(s.posts.calls.patches).toHaveLength(0) // the shared post is untouched
    const body = s.posts.calls.puts[0]?.body as { patch: Record<string, unknown>; options: Record<string, unknown> }
    expect(body.options).toEqual({ open_tracking: false, lists: ['l1'] })
    expect(body.patch).toEqual({
      email: { ...documentFixture(), subject: 'Spring sale!', preheader: 'Only this week' },
    })
  })

  it('an unfinished image or button block is marked, left out of the stored document, and blocks save and publish', async () => {
    const { s, user } = open()

    await user.type(await screen.findByLabelText(/^Subject/), '!')
    expect(save()).toBeEnabled()
    await addBlock(user, 'Button')
    const button = await block(3)
    expect(within(button).getByText(/Unfinished/)).toBeInTheDocument()
    await user.type(within(button).getByLabelText('Button text'), 'Shop now')
    await user.type(within(button).getByLabelText('Link'), 'example.com')
    expect(within(button).getByText('Enter the full link, starting with https://')).toBeInTheDocument()

    expect(save()).toBeDisabled()
    expect(publish()).toBeDisabled()
    expect(screen.getByText(/Newsletter: 1 email block is not finished/)).toBeInTheDocument()
    await addBlock(user, 'Image')
    expect(screen.getByText(/Newsletter: 2 email blocks are not finished/)).toBeInTheDocument()

    // What the target's override holds is the finished blocks only: the check sends it as it is.
    expect(s.posts.calls.puts).toHaveLength(0)
    await user.click(screen.getByRole('button', { name: 'Check' }))
    await waitFor(() => {
      expect(s.posts.calls.validates).toHaveLength(1)
    })
    const sent = s.posts.calls.validates[0]?.body as {
      overrides: Record<string, { patch: { email: EmailDocument } }>
    }
    expect(sent.overrides.a3.patch.email).toEqual({ ...documentFixture(), subject: 'Spring sale!' })
  })

  it('leaving with only an unfinished block asks first', async () => {
    const { user, router } = open()

    await addBlock(user, 'Button')
    await user.type(within(await block(3)).getByLabelText('Button text'), 'Shop now')
    expect(save()).toBeDisabled()

    await act(() => router.navigate('/compose'))
    const dialog = await screen.findByRole('alertdialog')
    expect(within(dialog).getByText('Leave without saving?')).toBeInTheDocument()
    await user.click(within(dialog).getByRole('button', { name: 'Cancel' }))
    expect(router.state.location.pathname).toBe('/compose/p1')
    expect(within(await block(3)).getByLabelText('Button text')).toHaveValue('Shop now')
  })

  describe('a stored block the editor calls unfinished (another client saved it)', () => {
    const storedImage = () =>
      emailPost(
        documentFixture({
          blocks: [
            { type: 'heading', level: 'h1', text: 'Hello' },
            { type: 'image', asset: 'm1', alt: '' },
          ],
        }),
      )

    it('opens marked, not removed, and holds nothing back', async () => {
      open({ post: storedImage() })

      const image = await block(2)
      expect(image).toHaveAttribute('aria-label', 'Block 2: Image')
      expect(within(image).getByText(email.block.storedUnfinished)).toBeInTheDocument()
      expect(within(image).queryByText(email.block.unfinished)).toBeNull()
      expect(screen.queryByText(/email blocks? (is|are) not finished/)).toBeNull()
    })

    it('stays in the post when the subject or the shared text changes', async () => {
      const { s, user } = open({ post: storedImage() })
      await block(2)

      await user.type(screen.getByLabelText(/^Subject/), '!')
      await user.type(screen.getByLabelText('What do you want to say?'), ' more')
      await user.click(save())

      await waitFor(() => {
        expect(s.posts.calls.puts.length).toBeGreaterThan(0)
      })
      expect(savedDocument(s).blocks).toEqual([
        { type: 'heading', level: 'h1', text: 'Hello' },
        { type: 'image', asset: 'm1', alt: '' },
      ])
    })

    it('leaving it untouched does not ask', async () => {
      const { router } = open({ post: storedImage() })
      await block(2)

      await act(() => router.navigate('/compose'))

      await waitFor(() => {
        expect(router.state.location.pathname).toBe('/compose')
      })
      expect(screen.queryByRole('alertdialog')).toBeNull()
    })

    it('a block being written beside it stays held back when other fields change', async () => {
      const { user } = open({ post: storedImage() })
      await block(2)

      await addBlock(user, 'Button')
      await user.type(within(await block(3)).getByLabelText('Button text'), 'Shop now')
      expect(screen.getByText(/Newsletter: 1 email block is not finished/)).toBeInTheDocument()
      await user.type(screen.getByLabelText('What do you want to say?'), ' more')

      expect(screen.getByText(/Newsletter: 1 email block is not finished/)).toBeInTheDocument()
      expect(save()).toBeDisabled()
      expect(within(await block(3)).getByLabelText('Button text')).toHaveValue('Shop now')
      expect(within(await block(2)).getByText(email.block.storedUnfinished)).toBeInTheDocument()
    })

    it('once changed and still unfinished, it is held back like any draft', async () => {
      const { user } = open({ post: storedImage() })

      await user.type(within(await block(2)).getByLabelText(/^Alt text/), ' ')

      expect(await screen.findByText(/Newsletter: 1 email block is not finished/)).toBeInTheDocument()
      expect(within(await block(2)).getByText(email.block.unfinished)).toBeInTheDocument()
    })
  })

  describe('an unfinished block is kept while its editor is not shown', () => {
    const twoTargets = () => emailPost(documentFixture(), {}, { targets: ['a3', 'a1'] })

    it('switching tabs and back keeps the block, and save stays blocked', async () => {
      const { user } = open({ post: twoTargets() })

      await addBlock(user, 'Button')
      await user.type(within(await block(3)).getByLabelText('Button text'), 'Shop now')
      await user.click(screen.getByRole('tab', { name: /Shop/ }))
      expect(screen.queryByRole('list', { name: 'Email blocks' })).toBeNull()
      expect(save()).toBeDisabled()
      expect(screen.getByText(/Newsletter: 1 email block is not finished/)).toBeInTheDocument()

      await user.click(screen.getByRole('tab', { name: /Newsletter/ }))
      const button = await block(3)
      expect(button).toHaveAttribute('aria-label', 'Block 3: Button')
      expect(within(button).getByLabelText('Button text')).toHaveValue('Shop now')
      expect(within(button).getByText(/Unfinished/)).toBeInTheDocument()
      expect(save()).toBeDisabled()
    })

    it('removing the target clears its blocker', async () => {
      const { user } = open({ post: twoTargets() })

      await addBlock(user, 'Button')
      expect(screen.getByText(/Newsletter: 1 email block is not finished/)).toBeInTheDocument()
      await user.click(screen.getByRole('checkbox', { name: 'Newsletter' }))

      await waitFor(() => {
        expect(screen.queryByText(/not finished/)).toBeNull()
      })
      expect(save()).toBeEnabled()
      // Back on the post, the account starts again from what is stored, with no unfinished block.
      await user.click(screen.getByRole('checkbox', { name: 'Newsletter' }))
      await user.click(await screen.findByRole('tab', { name: /Newsletter/ }))
      expect((await blocks()).map((b) => b.getAttribute('aria-label'))).toEqual(['Block 1: Heading', 'Block 2: Text'])
    })

    it('crossing to the narrow layout keeps the block', async () => {
      let wide = true
      const listeners = new Set<() => void>()
      const original = typeof window.matchMedia === 'function' ? window.matchMedia.bind(window) : undefined
      window.matchMedia = ((query: string) => ({
        get matches() {
          return wide
        },
        media: query,
        addEventListener: (_: string, fn: () => void) => listeners.add(fn),
        removeEventListener: (_: string, fn: () => void) => listeners.delete(fn),
      })) as unknown as typeof window.matchMedia
      try {
        const { user } = open({ post: twoTargets() })

        await addBlock(user, 'Button')
        await user.type(within(await block(3)).getByLabelText('Button text'), 'Shop now')
        wide = false
        act(() => {
          for (const fn of listeners) fn()
        })

        expect(screen.queryByRole('tab', { name: /Shop/ })).toBeNull()
        expect(within(await block(3)).getByLabelText('Button text')).toHaveValue('Shop now')
        expect(save()).toBeDisabled()
      } finally {
        if (original) window.matchMedia = original
        else Reflect.deleteProperty(window, 'matchMedia')
      }
    })
  })

  it('finishing or removing the block unblocks save', async () => {
    const { s, user } = open()

    await addBlock(user, 'Button')
    await addBlock(user, 'Image')
    expect(save()).toBeDisabled()
    await user.click(within(await block(4)).getByRole('button', { name: 'Remove' }))
    expect(save()).toBeDisabled()
    const button = await block(3)
    await user.type(within(button).getByLabelText('Button text'), 'Shop now')
    await user.type(within(button).getByLabelText('Link'), 'https://example.com/shop')

    expect(screen.queryByText(/not finished/)).toBeNull()
    expect(within(await block(3)).queryByText('Enter the full link, starting with https://')).toBeNull()
    expect(save()).toBeEnabled()
    expect(publish()).toBeEnabled()
    await user.click(save())
    await waitFor(() => {
      expect(s.posts.calls.puts).toHaveLength(1)
    })
    expect(savedDocument(s).blocks.at(-1)).toEqual({
      type: 'button',
      label: 'Shop now',
      url: 'https://example.com/shop',
    })
  })

  it('blocks keep their order around an unfinished one', async () => {
    const { s, user } = open()

    await addBlock(user, 'Button')
    await user.click(within(await block(3)).getByRole('button', { name: 'Move up' }))
    await addBlock(user, 'Divider')
    // The unfinished button sits between the heading and the text; the divider is stored after the text.
    expect((await blocks()).map((b) => b.getAttribute('aria-label'))).toEqual([
      'Block 1: Heading',
      'Block 2: Button',
      'Block 3: Text',
      'Block 4: Divider',
    ])
    const button = await block(2)
    await user.type(within(button).getByLabelText('Button text'), 'Go')
    await user.type(within(button).getByLabelText('Link'), 'https://example.com/')
    await user.click(save())

    await waitFor(() => {
      expect(s.posts.calls.puts).toHaveLength(1)
    })
    expect(savedDocument(s).blocks.map((b) => b.type)).toEqual(['heading', 'button', 'text', 'divider'])
  })

  it('email violations from validation point at the block', async () => {
    const post = emailPost(
      documentFixture({
        blocks: [
          { type: 'heading', level: 'h1', text: 'Hello' },
          { type: 'text', text: 'Look:' },
          { type: 'image', asset: 'm1', alt: 'x' },
        ],
      }),
    )
    const { user } = open({
      post,
      validations: [
        {
          valid: false,
          violations: [],
          targets: [
            {
              account_id: 'a3',
              violations: [
                {
                  code: 'agent_rule',
                  path: 'email.blocks[2].alt',
                  params: { message: { key: 'email.alt_short', en: 'Describe the image for readers.' } } as never,
                },
              ],
            },
          ],
        },
      ],
    })

    // An unfinished block above it moves it on screen, not in the stored document.
    await addBlock(user, 'Button')
    await user.click(within(await block(4)).getByRole('button', { name: 'Move up' }))
    await user.click(within(await block(3)).getByRole('button', { name: 'Move up' }))
    await user.click(screen.getByRole('button', { name: 'Check' }))

    const image = await block(4)
    expect(image).toHaveAttribute('aria-label', 'Block 4: Image')
    expect(await within(image).findByText('Describe the image for readers.')).toBeInTheDocument()
    expect(image).toHaveAttribute('data-invalid', 'true')
    expect(within(await block(3)).queryByText('Describe the image for readers.')).toBeNull()
  })

  describe('in an rtl app', () => {
    beforeEach(() => {
      document.documentElement.dir = 'rtl'
    })
    afterEach(() => {
      document.documentElement.dir = 'ltr'
    })

    it('rtl app with an en-US document keeps the document ltr', async () => {
      const { container } = open()

      // The email's words run in its own language and direction; the block's controls follow the app.
      const text = within(await block(2)).getByLabelText('Paragraph')
      expect(text).toHaveAttribute('dir', 'ltr')
      expect(text).toHaveAttribute('lang', 'en-US')
      expect(within(await block(1)).getByLabelText('Heading text')).toHaveAttribute('dir', 'ltr')
      // Nothing inside the editor sets a direction or language around the controls.
      const editor = screen.getByRole('region', { name: 'Email' })
      const move = within(await block(2)).getByRole('button', { name: 'Move up' })
      expect(move.closest('[dir]')?.contains(editor)).toBe(true)
      expect(move.closest('[lang]')?.contains(editor) ?? true).toBe(true)
      expect(screen.getByLabelText(/^Subject/)).toHaveAttribute('dir', 'auto')
      expect(screen.getByLabelText(/^Preview text/)).toHaveAttribute('dir', 'auto')
      expect(container.innerHTML).not.toMatch(/(^|\s)(left|right|ml|mr|pl|pr)-/)
    })
  })

  it('the preview link is offered only where the preview is', async () => {
    const html = documentFixture({ blocks: [{ type: 'html', html: '<p>Hi</p>' }] })
    const OWNER = 'owner-1'
    const first = open({ post: emailPost(html) })
    expect(await screen.findByRole('link', { name: 'See how it looks in the preview' })).toHaveAttribute(
      'href',
      '#email-preview-a3',
    )
    first.unmount()

    open(
      { post: emailPost(html) },
      { actAs: OWNER, workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture(OWNER, { level: 'view' })] },
    )
    expect(await screen.findByLabelText(/^Subject/)).toHaveAttribute('readonly')
    expect(screen.queryByRole('link', { name: 'See how it looks in the preview' })).toBeNull()
  })

  it('the sticky preview column is never taller than the window', async () => {
    open()

    const column = (await screen.findByRole('region', { name: 'Preview' })).parentElement
    expect(column?.className).toContain('xl:sticky')
    expect(column?.className).toContain('xl:max-h-[calc(100dvh-2rem)]')
    expect(column?.className).toContain('xl:overflow-y-auto')
  })

  it('view level is read-only', async () => {
    const OWNER = 'owner-1'
    open(
      {},
      {
        actAs: OWNER,
        workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture(OWNER, { level: 'view' })],
      },
    )

    const subject = await screen.findByLabelText(/^Subject/)
    expect(subject).toHaveAttribute('readonly')
    expect(within(await block(2)).getByLabelText('Paragraph')).toHaveAttribute('readonly')
    expect(screen.queryByRole('button', { name: 'Add block' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Move up' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Remove' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Insert merge field' })).toBeNull()
    for (const box of await screen.findAllByRole('checkbox', { name: /Newsletter|Customers/ })) {
      expect(box).toBeDisabled()
    }
  })
})
