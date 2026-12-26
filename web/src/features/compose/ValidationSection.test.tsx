import { screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import type { components } from '@/api/schema'
import { accountFixture, platformFixture, postFixture } from '@/test/fixtures'
import { mockPostsServer } from '@/test/postsServer'
import { renderRouted } from '@/test/render'
import { ComposerRoute } from './ComposerPage'
import type { FormatSpec } from './formats'

const routes = [{ path: '/compose/:postId', element: <ComposerRoute /> }]

const format: FormatSpec = {
  id: 'text',
  media: { aspect_ratios: [], kinds: ['image'], max_count: 4, min_count: 0, mime_types: [], safe_zones: [] },
  text: { max: 280, measure: 'graphemes', required: true },
}
const shop = accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' })
const bluesky = platformFixture('p1', 'Bluesky', { formats: [format] })

function setup(notices: components['schemas']['PostNotice'][]) {
  mockPostsServer({
    post: postFixture({ id: 'p1', targets: ['a1'] }),
    accounts: [shop],
    platforms: [bluesky],
    validations: [
      {
        valid: true,
        violations: [],
        targets: [{ account_id: 'a1', format: 'image', violations: [], notices }],
      },
    ],
  })
  const user = userEvent.setup()
  renderRouted(routes, { route: '/compose/p1' })
  return user
}

describe('ValidationSection', () => {
  it('shows a notice when a photo will be sent as a smaller copy', async () => {
    const user = setup([
      {
        code: 'image_will_shrink',
        path: 'media[1]',
        params: { media_id: 'm2', bytes: 5_100_000, pixels: 25_000_000, max_bytes: 2_000_000 } as never,
      },
    ])

    await user.click(await screen.findByRole('button', { name: 'Check' }))

    expect(
      await screen.findByText(
        'Photo 2 is 5.1 MB. Bluesky accepts up to 2 MB, so a smaller copy will be sent. The photo in your library is not changed.',
      ),
    ).toBeInTheDocument()
    expect(screen.getByText('No problems found.')).toBeInTheDocument()
  })

  it('words a pixel limit in megapixels', async () => {
    const user = setup([
      {
        code: 'image_will_shrink',
        path: 'media[0]',
        params: { media_id: 'm1', bytes: 1_500_000, pixels: 50_100_000, max_pixels: 8_300_000 } as never,
      },
    ])

    await user.click(await screen.findByRole('button', { name: 'Check' }))

    expect(
      await screen.findByText(
        'Photo 1 is 50.1 megapixels. Bluesky accepts up to 8.3 megapixels, so a smaller copy will be sent. The photo in your library is not changed.',
      ),
    ).toBeInTheDocument()
  })

  it('uses the singular megapixel for a value that rounds to one', async () => {
    const user = setup([
      {
        code: 'image_will_shrink',
        path: 'media[0]',
        params: { media_id: 'm1', bytes: 1_500_000, pixels: 1_040_000, max_pixels: 1_000_000 } as never,
      },
    ])

    await user.click(await screen.findByRole('button', { name: 'Check' }))

    expect(
      await screen.findByText(
        'Photo 1 is 1 megapixel. Bluesky accepts up to 1 megapixel, so a smaller copy will be sent. The photo in your library is not changed.',
      ),
    ).toBeInTheDocument()
  })
})
