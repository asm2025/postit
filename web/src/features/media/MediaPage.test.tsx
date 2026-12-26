import { fireEvent, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { useState } from 'react'
import { API, delegatedWorkspaceFixture, ownWorkspaceFixture } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { mediaFixture, mockUploadServer } from '@/test/uploadServer'
import { MediaPage } from './MediaPage'
import { MediaPicker } from './MediaPicker'
import type { Media } from './queries'
import { saveUpload } from './uploadStore'

const MB = 1024 * 1024

function mockLibrary(rows: Media[], usage = { used_bytes: 2 * MB, quota_bytes: 10 * MB }) {
  server.use(
    http.get(`${API}/api/v1/media/usage`, () => HttpResponse.json(usage)),
    http.get(`${API}/api/v1/media`, () =>
      HttpResponse.json({ data: rows, page: 1, page_size: 20, total: rows.length }),
    ),
    http.get(`${API}/api/v1/media/:id/view-url`, ({ params }) =>
      HttpResponse.json({
        content_url: `https://cdn.test/${String(params.id)}`,
        thumbnail_url: `https://cdn.test/${String(params.id)}/thumb.jpg`,
        expires_at: '2030-01-01T00:10:00Z',
      }),
    ),
  )
}

const photo = (over: Partial<Media> = {}) => mediaFixture({ id: 'm1', original_filename: 'beach.png', ...over })

beforeEach(() => {
  sessionStorage.clear()
})

describe('MediaPage', () => {
  it('says hidden data is removed from uploads', async () => {
    mockLibrary([])
    renderApp(<MediaPage />)

    expect(
      await screen.findByText('postit removes location, camera, and other hidden data from files you upload.'),
    ).toBeInTheDocument()
  })

  it('shows thumbnails through view URLs', async () => {
    mockLibrary([photo(), photo({ id: 'm2', original_filename: 'cat.png', has_thumbnail: false })])
    const { container } = renderApp(<MediaPage />)

    await waitFor(() => {
      expect(container.querySelector('img[src="https://cdn.test/m1/thumb.jpg"]')).not.toBeNull()
    })
    expect(container.querySelector('img[src$="m2/thumb.jpg"]')).toBeNull()
    expect(screen.getByText('beach.png')).toHaveAttribute('dir', 'auto')
  })

  it('shows used of quota, and unlimited at 0', async () => {
    mockLibrary([])
    const first = renderApp(<MediaPage />)
    expect(await screen.findByText('2 MB of 10 MB used')).toBeInTheDocument()
    first.unmount()

    mockLibrary([], { used_bytes: 2 * MB, quota_bytes: 0 })
    renderApp(<MediaPage />)
    expect(await screen.findByText('2 MB used (no limit)')).toBeInTheDocument()
    expect(screen.queryByRole('progressbar')).toBeNull()
  })

  it('says "0 bytes" for an empty library and "1 byte" for one byte, in the plural', async () => {
    mockLibrary([], { used_bytes: 0, quota_bytes: 20 * 1024 * MB })
    const first = renderApp(<MediaPage />)
    expect(await screen.findByText('0 bytes of 20 GB used')).toBeInTheDocument()
    first.unmount()

    mockLibrary([], { used_bytes: 1, quota_bytes: 20 * 1024 * MB })
    renderApp(<MediaPage />)
    expect(await screen.findByText('1 byte of 20 GB used')).toBeInTheDocument()
  })

  it('after a reload an unfinished upload asks for the same file and resumes', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.seed('old', { size: 10, offset: 4 })
    saveUpload({
      sessionId: 'old',
      owner: null,
      name: 'a.png',
      size: 10,
      lastModified: 5,
      chunkMax: 4,
      expiresAt: null,
    })
    mockLibrary([photo({ id: 'old', status: 'uploading', has_thumbnail: false, original_filename: 'a.png' })])
    const user = userEvent.setup()
    renderApp(<MediaPage />)

    expect(await screen.findByText('Pick the same file to continue')).toBeInTheDocument()
    const same = new File([new Uint8Array(10)], 'a.png', { lastModified: 5, type: 'image/png' })
    await user.upload(screen.getByLabelText('Continue the upload of a.png'), same)

    await waitFor(() => {
      expect(s.calls.complete).toEqual(['old'])
    })
    expect(s.calls.start).toHaveLength(0)
    expect(s.calls.put.map((p) => p.range)).toEqual(['bytes 4-7/10', 'bytes 8-9/10'])
  })

  it('a different file picked to continue is refused, with the one it needs', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.seed('old', { size: 10, offset: 4 })
    saveUpload({
      sessionId: 'old',
      owner: null,
      name: 'a.png',
      size: 10,
      lastModified: 5,
      chunkMax: 4,
      expiresAt: null,
    })
    mockLibrary([photo({ id: 'old', status: 'uploading', has_thumbnail: false, original_filename: 'a.png' })])
    const user = userEvent.setup()
    renderApp(<MediaPage />)

    const other = new File([new Uint8Array(12)], 'a.png', { lastModified: 5, type: 'image/png' })
    await user.upload(await screen.findByLabelText('Continue the upload of a.png'), other)

    expect(await screen.findByRole('alert')).toHaveTextContent('That is a different file. Pick a.png (10 bytes)')
    expect(s.calls.start).toHaveLength(0)
    expect(s.calls.put).toHaveLength(0)
  })

  it('a row with no session in this tab shows only its status', async () => {
    mockLibrary([photo({ id: 'elsewhere', status: 'uploading', has_thumbnail: false })])
    renderApp(<MediaPage />)

    expect(await screen.findByText('Uploading')).toBeInTheDocument()
    expect(screen.queryByText('Pick the same file to continue')).toBeNull()
  })

  it('a dropped file starts an upload and shows progress', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.faults.put.push('hang')
    mockLibrary([])
    renderApp(<MediaPage />)
    const zone = await screen.findByRole('group', { name: 'Upload files' })

    fireEvent.drop(zone, { dataTransfer: { files: [new File([new Uint8Array(10)], 'drop.png', { lastModified: 9 })] } })

    expect(await screen.findByRole('progressbar', { name: 'Uploading drop.png' })).toBeInTheDocument()
    await waitFor(() => {
      expect(s.calls.put).toHaveLength(1)
    })
  })

  it('a view-level grant sees no upload or delete', async () => {
    mockLibrary([photo()])
    const user = userEvent.setup()
    renderApp(<MediaPage />, {
      actAs: 'owner-1',
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner-1', { level: 'view' })],
    })

    await user.click(await screen.findByRole('button', { name: 'beach.png' }))
    expect(await screen.findByText('File details')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Upload' })).toBeNull()
    expect(screen.queryByRole('group', { name: 'Upload files' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Delete' })).toBeNull()
  })

  it('delete asks first and then removes the file', async () => {
    const deleted: string[] = []
    mockLibrary([photo()])
    server.use(
      http.delete(`${API}/api/v1/media/:id`, ({ params }) => {
        deleted.push(String(params.id))
        return new HttpResponse(null, { status: 204 })
      }),
    )
    const user = userEvent.setup()
    renderApp(<MediaPage />)

    await user.click(await screen.findByRole('button', { name: 'beach.png' }))
    await user.click(await screen.findByRole('button', { name: 'Delete' }))
    expect(deleted).toEqual([])
    const dialog = await screen.findByRole('alertdialog')
    await user.click(within(dialog).getByRole('button', { name: 'Delete' }))

    await waitFor(() => {
      expect(deleted).toEqual(['m1'])
    })
  })

  it('media_in_use explains and keeps the item', async () => {
    mockLibrary([photo()])
    server.use(
      http.delete(`${API}/api/v1/media/:id`, () =>
        HttpResponse.json(
          { code: 'media_in_use' },
          { status: 409, headers: { 'Content-Type': 'application/problem+json' } },
        ),
      ),
    )
    const user = userEvent.setup()
    renderApp(<MediaPage />)

    await user.click(await screen.findByRole('button', { name: 'beach.png' }))
    await user.click(await screen.findByRole('button', { name: 'Delete' }))
    await user.click(within(await screen.findByRole('alertdialog')).getByRole('button', { name: 'Delete' }))

    expect(
      await screen.findByText('This file is used by a post or a scheduled job, so it cannot be deleted yet.'),
    ).toBeInTheDocument()
    expect(screen.getByText('File details')).toBeInTheDocument()
  })
})

describe('MediaPicker', () => {
  it('returns the chosen ids in the order they were picked', async () => {
    mockLibrary([
      photo({ id: 'm1', original_filename: 'one.png' }),
      photo({ id: 'm2', original_filename: 'two.png' }),
      photo({ id: 'm3', original_filename: 'three.png' }),
      photo({ id: 'm4', original_filename: 'busy.png', status: 'processing' }),
    ])
    const picked: string[][] = []
    function Host() {
      const [open, setOpen] = useState(true)
      return (
        <MediaPicker
          open={open}
          onOpenChange={setOpen}
          selected={[]}
          onConfirm={(ids) => {
            picked.push(ids)
          }}
        />
      )
    }
    const user = userEvent.setup()
    renderApp(<Host />)

    await user.click(await screen.findByRole('button', { name: 'three.png' }))
    await user.click(screen.getByRole('button', { name: 'one.png' }))
    expect(screen.queryByRole('button', { name: 'busy.png' })).toBeNull()
    await user.click(screen.getByRole('button', { name: 'Use 2 files' }))

    expect(picked).toEqual([['m3', 'm1']])
  })
})
