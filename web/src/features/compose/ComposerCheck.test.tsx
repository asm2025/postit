import { screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { accountFixture, API, platformFixture, postFixture } from '@/test/fixtures'
import { mockPostsServer } from '@/test/postsServer'
import { renderRouted } from '@/test/render'
import { server } from '@/test/server'
import { mediaFixture } from '@/test/uploadServer'
import { ComposerRoute } from './ComposerPage'
import type { FormatSpec } from './formats'

const routes = [{ path: '/compose/:postId', element: <ComposerRoute /> }]

const format: FormatSpec = {
  id: 'text',
  media: { aspect_ratios: [], kinds: ['image'], max_count: 4, min_count: 0, mime_types: [], safe_zones: [] },
  text: { max: 100, measure: 'graphemes', required: true },
}
const cafe = accountFixture({ id: 'a2', display_name: 'Café', platform: 'p2' })
const pixel = platformFixture('p2', 'Pixelfed', { formats: [format] })

function mediaItems() {
  server.use(
    http.get(`${API}/api/v1/media/:id`, ({ params }) =>
      HttpResponse.json(mediaFixture({ id: String(params.id), original_filename: `${String(params.id)}.png` })),
    ),
  )
}

describe('check and fixes in the composer', () => {
  it('shorten_text opens the account text with the limit and selects the overflow', async () => {
    mockPostsServer({
      post: postFixture({ id: 'p1', text: 'x'.repeat(120), targets: ['a2'] }),
      accounts: [cafe],
      platforms: [pixel],
      validations: [
        {
          valid: false,
          violations: [],
          targets: [
            {
              account_id: 'a2',
              violations: [
                {
                  code: 'text_too_long',
                  path: 'text',
                  params: { actual: 120, max: 100 } as never,
                  fix: { type: 'shorten_text', max: 100 },
                },
              ],
            },
          ],
        },
      ],
    })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/p1' })

    await user.click(await screen.findByRole('button', { name: 'Check' }))
    await user.click(await screen.findByRole('button', { name: 'Shorten the text to 100' }))

    const own = await screen.findByRole('radio', { name: 'Change it for this account' })
    expect(own).toBeChecked()
    await waitFor(() => {
      const field = screen.getAllByLabelText('What do you want to say?').find((el) => el.id === 'target-text-a2')
      expect(field).toBeDefined()
      expect(document.activeElement).toBe(field)
    })
    const field = document.activeElement as HTMLTextAreaElement
    expect(field.value).toBe('x'.repeat(120))
    expect([field.selectionStart, field.selectionEnd]).toEqual([100, 120])
    // Only the account's own counter reads 120 of 100: the shared text no longer goes to that account.
    expect(await screen.findAllByText('120 / 100')).toHaveLength(1)
  })

  it('remove_media drops the file from the post', async () => {
    mediaItems()
    mockPostsServer({
      post: postFixture({
        id: 'p1',
        targets: ['a2'],
        media: [
          { media_id: 'm1', position: 0, alt_text: null },
          { media_id: 'm2', position: 1, alt_text: null },
        ],
      }),
      accounts: [cafe],
      platforms: [pixel],
      validations: [
        {
          valid: false,
          violations: [{ code: 'media_count', path: 'media', fix: { type: 'remove_media', index: 0 } }],
          targets: [],
        },
      ],
    })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/p1' })
    await screen.findByLabelText('Description of m1.png')

    await user.click(await screen.findByRole('button', { name: 'Check' }))
    // The fix button sits in the result list; the file's own remove button has a different name.
    await user.click(await screen.findByRole('button', { name: 'Remove this file' }))

    await waitFor(() => {
      expect(screen.queryByLabelText('Description of m1.png')).toBeNull()
    })
    expect(screen.getByLabelText('Description of m2.png')).toBeInTheDocument()
  })

  it('fit and trim hints are shown and never act', async () => {
    mockPostsServer({
      post: postFixture({ id: 'p1', targets: ['a2'] }),
      accounts: [cafe],
      platforms: [pixel],
      validations: [
        {
          valid: false,
          violations: [],
          targets: [
            {
              account_id: 'a2',
              violations: [{ code: 'media_aspect_ratio', fix: { type: 'fit', aspect: '1:1' } }],
            },
          ],
        },
      ],
    })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/p1' })

    await user.click(await screen.findByRole('button', { name: 'Check' }))

    expect(await screen.findByText('Needs a 1:1 crop')).toBeInTheDocument()
  })

  it('says when there are no problems', async () => {
    mockPostsServer({ post: postFixture({ id: 'p1', targets: ['a2'] }), accounts: [cafe], platforms: [pixel] })
    const user = userEvent.setup()
    renderRouted(routes, { route: '/compose/p1' })

    await user.click(await screen.findByRole('button', { name: 'Check' }))

    expect(await screen.findByText('No problems found.')).toBeInTheDocument()
  })
})
