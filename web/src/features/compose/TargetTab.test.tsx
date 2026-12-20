import { screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import {
  accountFixture,
  delegatedWorkspaceFixture,
  ownWorkspaceFixture,
  platformFixture,
  postFixture,
} from '@/test/fixtures'
import { mockPostsServer } from '@/test/postsServer'
import { renderApp } from '@/test/render'
import { ComposerProvider, useComposer } from './ComposerProvider'
import type { FormatSpec } from './formats'
import { SharedCounters } from './SharedCounters'
import { TargetPicker } from './TargetPicker'
import { TargetTabs } from './TargetTabs'

const media = (over: Partial<FormatSpec['media']> = {}): FormatSpec['media'] => ({
  aspect_ratios: [],
  kinds: ['image'],
  max_count: 4,
  min_count: 0,
  mime_types: [],
  safe_zones: [],
  ...over,
})
const textFormat = (max: number, measure: FormatSpec['text']['measure'] = 'graphemes'): FormatSpec => ({
  id: 'text',
  media: media(),
  text: { max, measure, required: true },
})

const chirper = platformFixture('p1', 'Chirper', { formats: [textFormat(280)] })
const pixel = platformFixture('p2', 'Pixelfed', { formats: [textFormat(100)] })
const mailer = platformFixture('p3', 'Mailer', { kind: 'direct', formats: [] })

const shop = accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' })
const cafe = accountFixture({ id: 'a2', display_name: 'Café', platform: 'p2' })
const news = accountFixture({ id: 'a3', display_name: 'Newsletter', platform: 'p3' })
const stale = accountFixture({ id: 'a4', display_name: 'Old login', platform: 'p1', status: 'needs_reconnect' })

function StateOut() {
  const { state } = useComposer()
  return <output aria-label="draft">{JSON.stringify({ targets: state.targets, overrides: state.overrides })}</output>
}

const draft = () =>
  JSON.parse(screen.getByLabelText('draft').textContent) as {
    targets: string[]
    overrides: Record<string, { patch: Record<string, unknown>; options: Record<string, unknown> }>
  }

function setup(
  server: Parameters<typeof mockPostsServer>[0],
  post = postFixture({ id: 'p1', targets: [] }),
  opts = {},
) {
  const s = mockPostsServer({ post, platforms: [chirper, pixel, mailer], ...server })
  const view = renderApp(
    <ComposerProvider initial={{ post, etag: s.etag() }}>
      <TargetPicker readOnly={false} />
      <TargetTabs active={null} onActive={() => undefined} readOnly={false} />
      <SharedCounters />
      <StateOut />
    </ComposerProvider>,
    opts,
  )
  return { s, user: userEvent.setup(), ...view }
}

describe('TargetPicker', () => {
  it('picks accounts and shows what needs reconnecting as not pickable', async () => {
    const { user } = setup({ accounts: [shop, stale] })

    await user.click(await screen.findByRole('checkbox', { name: 'Shop' }))
    expect(draft().targets).toEqual(['a1'])
    const old = screen.getByRole('checkbox', { name: 'Old login' })
    expect(old).toBeDisabled()
    expect(screen.getByText('Needs reconnecting')).toBeInTheDocument()
  })

  it('picking a group adds its visible accounts only', async () => {
    const { user } = setup({
      accounts: [shop, cafe, stale],
      groups: [
        {
          id: 'g1',
          name: 'Everything',
          account_ids: ['a1', 'a2', 'a4', 'hidden'],
          created_at: 'x',
          updated_at: 'x',
        } as never,
      ],
    })

    await user.click(await screen.findByRole('button', { name: 'Add Everything' }))

    expect(draft().targets.sort()).toEqual(['a1', 'a2'])
  })

  it('a limited delegate sees only the accounts the server shows', async () => {
    setup({ accounts: [cafe] }, postFixture({ id: 'p1' }), {
      actAs: 'owner-1',
      workspaces: [
        ownWorkspaceFixture(),
        delegatedWorkspaceFixture('owner-1', { all_accounts: false, account_ids: ['a2'] }),
      ],
    })

    expect(await screen.findByRole('checkbox', { name: 'Café' })).toBeInTheDocument()
    expect(screen.queryByRole('checkbox', { name: 'Shop' })).toBeNull()
  })
})

describe('TargetTabs', () => {
  const targeted = (over = {}) => postFixture({ id: 'p1', targets: ['a1', 'a2'], text: 'Hello', ...over })

  it('an override changes only that target', async () => {
    const { user } = setup({ accounts: [shop, cafe] }, targeted())

    await user.click(await screen.findByRole('radio', { name: 'Change it for this account' }))

    expect(Object.keys(draft().overrides)).toEqual(['a1'])
    expect(draft().overrides.a1.patch).toMatchObject({ text: 'Hello' })
    await user.click(screen.getByRole('radio', { name: 'Use the shared post' }))
    expect(draft().overrides).toEqual({})
  })

  it('the counter uses the selected format of each target', async () => {
    const { user } = setup({ accounts: [shop, cafe] }, targeted({ text: 'x'.repeat(120) }))

    // The shared text against each limit, the tightest first.
    await waitFor(() => {
      expect(screen.getAllByText(/ \/ /).map((n) => n.textContent)).toEqual(['120 / 100', '120 / 280'])
    })
    await user.click(await screen.findByRole('radio', { name: 'Change it for this account' }))
    const own = await screen.findByLabelText('What do you want to say?')
    await user.clear(own)
    await user.type(own, 'short')
    expect(await screen.findByText('5 / 280')).toBeInTheDocument()
    // Shop has its own text now: the shared text is counted only for the account that still gets it.
    expect(screen.getAllByText(/ \/ /).map((n) => n.textContent)).toEqual(['5 / 280', '120 / 100'])
  })

  it('a target text counts under the measure of its own format, including link and tags when it says so', async () => {
    const withTags = platformFixture('p1', 'Chirper', {
      formats: [
        {
          id: 'text',
          media: media(),
          text: { max: 40, measure: 'utf16_units', required: true, includes_link_and_tags: true },
        },
      ],
    })
    const s = mockPostsServer({
      post: targeted({ text: 'hi', tags: ['one'], link: 'https://a.example/' }),
      accounts: [shop],
      platforms: [withTags],
    })
    renderApp(
      <ComposerProvider
        initial={{ post: targeted({ text: 'hi', tags: ['one'], link: 'https://a.example/' }), etag: s.etag() }}
      >
        <SharedCounters />
        <TargetTabs active={null} onActive={() => undefined} readOnly={false} />
      </ComposerProvider>,
    )

    // "hi", the link, and "#one" joined by blank lines: 2 + 2 + 18 + 2 + 4.
    expect(await screen.findAllByText('28 / 40')).not.toHaveLength(0)
  })

  it('files for a target are a subset that keeps the order of the post', async () => {
    const post = targeted({
      media: [
        { media_id: 'm1', position: 0, alt_text: null },
        { media_id: 'm2', position: 1, alt_text: null },
        { media_id: 'm3', position: 2, alt_text: null },
      ],
    })
    const { user } = setup({ accounts: [shop] }, post)

    await user.click(await screen.findByRole('radio', { name: 'Change it for this account' }))
    const group = await screen.findByRole('group', { name: 'Files for this account' })
    const boxes = within(group).getAllByRole('checkbox')
    expect(boxes).toHaveLength(3)
    await user.click(boxes[1])
    expect(draft().overrides.a1.patch.media).toEqual(['m1', 'm3'])
    await user.click(boxes[1])
    // All of them again: the override inherits the post's files.
    expect(draft().overrides.a1.patch.media).toBeUndefined()
  })

  it('options render from the account schema and are kept in the override options', async () => {
    const { user } = setup(
      {
        accounts: [shop],
        publishOptions: {
          a1: {
            type: 'object',
            properties: {
              board: { type: 'string', maxLength: 40, 'x-postit-label': { key: 'p1.board', en: 'Board' } },
            },
            additionalProperties: false,
          },
        },
      },
      targeted({ targets: ['a1'] }),
    )

    await user.type(await screen.findByLabelText('Board'), 'Spring')

    await waitFor(() => {
      expect(draft().overrides.a1).toEqual({ patch: {}, options: { board: 'Spring' } })
    })
  })

  it('options outside the schema survive an options edit', async () => {
    const post = targeted({
      targets: ['a1'],
      overrides: [{ account_id: 'a1', patch: {}, options: { board: 'Old', lists: ['l1'] } as never, updated_at: 'x' }],
    })
    const { user } = setup(
      {
        accounts: [shop],
        publishOptions: {
          a1: {
            type: 'object',
            properties: { board: { type: 'string', 'x-postit-label': { key: 'p1.board', en: 'Board' } } },
            additionalProperties: false,
          },
        },
      },
      post,
    )

    const board = await screen.findByLabelText('Board')
    await user.clear(board)
    await user.type(board, 'New')

    await waitFor(() => {
      expect(draft().overrides.a1.options).toEqual({ board: 'New', lists: ['l1'] })
    })
  })

  it('a consent option has to be ticked', async () => {
    const { user } = setup(
      {
        accounts: [shop],
        publishOptions: {
          a1: {
            type: 'object',
            properties: {
              ack: {
                type: 'boolean',
                'x-postit-label': { key: 'p1.ack', en: 'Acknowledge' },
                'x-postit-consent-text': { key: 'p1.ackText', en: 'I have the right to post this.' },
              },
            },
            additionalProperties: false,
          },
        },
      },
      targeted({ targets: ['a1'] }),
    )

    const box = await screen.findByRole('checkbox', { name: 'I have the right to post this.' })
    expect(box).not.toBeChecked()
    expect(box).toBeRequired()
    await user.click(box)
    await waitFor(() => {
      expect(draft().overrides.a1.options).toEqual({ ack: true })
    })
  })

  it('a direct account shows the email placeholder instead of post fields', async () => {
    setup({ accounts: [news] }, targeted({ targets: ['a3'] }))

    expect(await screen.findByText('This kind of account has no email editor in the web app yet.')).toBeInTheDocument()
    expect(screen.queryByRole('radio', { name: 'Change it for this account' })).toBeNull()
  })

  it('a render prop fills a direct account instead of the placeholder', async () => {
    const post = targeted({ targets: ['a3'] })
    const s = mockPostsServer({ post, accounts: [news], platforms: [chirper, pixel, mailer] })
    renderApp(
      <ComposerProvider initial={{ post, etag: s.etag() }}>
        <TargetTabs
          active={null}
          onActive={() => undefined}
          readOnly={false}
          directContent={(account) => <p>Email editor for {account.display_name}</p>}
        />
      </ComposerProvider>,
    )

    expect(await screen.findByText('Email editor for Newsletter')).toBeInTheDocument()
  })

  it('a target that needs reconnecting can still be taken off the post', async () => {
    const { user } = setup({ accounts: [shop, stale] }, targeted({ targets: ['a1', 'a4'] }))

    const old = await screen.findByRole('checkbox', { name: 'Old login' })
    expect(old).toBeChecked()
    expect(old).toBeEnabled()
    await user.click(old)

    expect(draft().targets).toEqual(['a1'])
  })

  it('a target whose account is gone is listed and can be removed', async () => {
    const { user } = setup({ accounts: [shop] }, targeted({ targets: ['a1', 'gone'] }))

    const row = await screen.findByText('An account that is no longer available')
    expect(row).toBeInTheDocument()
    await user.click(screen.getByRole('button', { name: 'Remove from this post' }))

    expect(draft().targets).toEqual(['a1'])
  })

  it('an override that only picks files shows the shared text, not an empty box', async () => {
    const post = targeted({
      text: 'Shared words',
      media: [
        { media_id: 'm1', position: 0, alt_text: null },
        { media_id: 'm2', position: 1, alt_text: null },
      ],
      overrides: [{ account_id: 'a1', patch: { media: ['m1'] }, options: {}, updated_at: 'x' }],
    })
    setup({ accounts: [shop, cafe] }, post)

    expect(await screen.findByLabelText('What do you want to say?')).toHaveValue('Shared words')
  })

  describe.each(['ltr', 'rtl'] as const)('in %s', (dir) => {
    beforeEach(() => {
      document.documentElement.dir = dir
    })
    afterEach(() => {
      document.documentElement.dir = 'ltr'
    })

    it('renders with logical classes and the text in its own direction', async () => {
      const { user, container } = setup({ accounts: [shop] }, targeted({ targets: ['a1'] }))

      await user.click(await screen.findByRole('radio', { name: 'Change it for this account' }))

      expect(await screen.findByLabelText('What do you want to say?')).toHaveAttribute('dir', 'auto')
      expect(container.innerHTML).not.toMatch(/(^|\s)(left|right|ml|mr|pl|pr)-/)
    })
  })
})
