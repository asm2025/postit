import { screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { vi } from 'vitest'
import type { UploadItem } from '@/features/media/uploadQueue'
import { API } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { mediaFixture } from '@/test/uploadServer'
import { MediaThumb } from './MediaThumb'
import { UploadProgress } from './UploadProgress'

const physical = /(^|\s)(left|right|ml|mr|pl|pr)-/

describe.each(['ltr', 'rtl'] as const)('MediaThumb (%s)', (dir) => {
  beforeEach(() => {
    document.documentElement.dir = dir
    server.use(
      http.get(`${API}/api/v1/media/:id/view-url`, () =>
        HttpResponse.json({
          content_url: 'https://cdn.test/c',
          thumbnail_url: 'https://cdn.test/t.jpg',
          expires_at: '2030-01-01T00:10:00Z',
        }),
      ),
    )
  })
  afterEach(() => {
    document.documentElement.dir = 'ltr'
  })

  it('shows a status badge, the video length, and the name in its own direction', async () => {
    const { container } = renderApp(
      <MediaThumb
        media={mediaFixture({
          kind: 'video',
          status: 'processing',
          duration_ms: 65_000,
          original_filename: 'clip.mp4',
        })}
      />,
    )

    expect(await screen.findByText('Processing')).toBeInTheDocument()
    expect(screen.getByText('1:05')).toHaveAttribute('dir', 'ltr')
    expect(screen.getByText('clip.mp4')).toHaveAttribute('dir', 'auto')
    // A processing file has no thumbnail to show yet.
    expect(container.querySelector('img')).toBeNull()
    expect(container.innerHTML).not.toMatch(physical)
  })

  it('is a toggle button when it can be clicked, and says when it is selected', async () => {
    const onClick = vi.fn()
    const user = userEvent.setup()
    const { container } = renderApp(
      <MediaThumb media={mediaFixture({ original_filename: 'beach.png' })} selected onClick={onClick} />,
    )

    const button = await screen.findByRole('button', { name: 'beach.png' })
    expect(button).toHaveAttribute('aria-pressed', 'true')
    await user.click(button)
    expect(onClick).toHaveBeenCalledOnce()
    expect(container.innerHTML).not.toMatch(physical)
  })
})

describe.each(['ltr', 'rtl'] as const)('UploadProgress (%s)', (dir) => {
  beforeEach(() => {
    document.documentElement.dir = dir
  })
  afterEach(() => {
    document.documentElement.dir = 'ltr'
  })

  const item = (over: Partial<UploadItem>): UploadItem => ({
    id: 'u1',
    file: new File([new Uint8Array(10)], 'a.png'),
    owner: null,
    state: 'uploading',
    sent: 4,
    total: 10,
    ...over,
  })

  it('shows one row per file with its progress, and retry for a paused one', async () => {
    const onRetry = vi.fn()
    const onCancel = vi.fn()
    const user = userEvent.setup()
    const { container } = renderApp(
      <UploadProgress
        items={[item({}), item({ id: 'u2', state: 'stalled', file: new File([], 'b.png') })]}
        activeOwner={null}
        onRetry={onRetry}
        onCancel={onCancel}
      />,
    )

    expect(await screen.findByRole('progressbar', { name: 'Uploading a.png' })).toHaveAttribute('aria-valuenow', '4')
    expect(screen.getByText('Paused')).toBeInTheDocument()
    expect(screen.getAllByRole('button', { name: 'Try again' })).toHaveLength(1)
    await user.click(screen.getByRole('button', { name: 'Try again' }))
    expect(onRetry).toHaveBeenCalledWith('u2')
    await user.click(screen.getAllByRole('button', { name: 'Cancel' })[0])
    expect(onCancel).toHaveBeenCalledWith('u1')
    expect(container.innerHTML).not.toMatch(physical)
  })

  it('cannot resume a file of another workspace from here', async () => {
    renderApp(
      <UploadProgress
        items={[item({ state: 'stalled', owner: 'owner-a' })]}
        activeOwner="owner-b"
        onRetry={() => undefined}
        onCancel={() => undefined}
      />,
    )

    expect(await screen.findByRole('button', { name: 'Try again' })).toBeDisabled()
    expect(screen.getByText('Switch back to that workspace to resume.')).toBeInTheDocument()
  })
})
