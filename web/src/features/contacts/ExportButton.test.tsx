import { screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { vi } from 'vitest'
import { API } from '@/test/fixtures'
import { createTestClock } from '@/test/clock'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { http } from 'msw'
import { mockContactImport, problem } from './contactsServer'
import { ExportButton } from './ExportButton'

afterEach(() => {
  vi.restoreAllMocks()
})

describe('ExportButton', () => {
  it('export downloads and revokes the URL', async () => {
    const calls = mockContactImport()
    const created: Blob[] = []
    const events: string[] = []
    URL.createObjectURL = vi.fn((blob: Blob) => {
      created.push(blob)
      events.push('create')
      return 'blob:contacts'
    })
    const revoke = vi.fn(() => {
      events.push('revoke')
    })
    URL.revokeObjectURL = revoke
    const downloads: { href: string; name: string }[] = []
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(function (this: HTMLAnchorElement) {
      events.push('click')
      downloads.push({ href: this.href, name: this.download })
    })
    const clock = createTestClock(Date.parse('2030-01-05T12:00:00Z'))
    const user = userEvent.setup()
    renderApp(<ExportButton listId="l1" />, { clock })

    expect(await screen.findByText(/leading '/)).toBeInTheDocument()
    await user.click(screen.getByRole('button', { name: 'Export CSV' }))

    await waitFor(() => {
      expect(downloads).toEqual([{ href: 'blob:contacts', name: 'contacts-2030-01-05.csv' }])
    })
    expect(calls.exports[0].get('list_id')).toBe('l1')
    expect(await created[0].text()).toContain('ada@example.com,subscribed')
    expect(events).toEqual(['create', 'click', 'revoke'])
    expect(revoke).toHaveBeenCalledWith('blob:contacts')
  })

  it('sends no list_id for every contact, and shows a failure', async () => {
    const calls = mockContactImport()
    URL.createObjectURL = vi.fn(() => 'blob:x')
    URL.revokeObjectURL = vi.fn()
    vi.spyOn(HTMLAnchorElement.prototype, 'click').mockImplementation(() => undefined)
    const user = userEvent.setup()
    renderApp(<ExportButton />)
    await user.click(await screen.findByRole('button', { name: 'Export CSV' }))
    await waitFor(() => {
      expect(calls.exports).toHaveLength(1)
    })
    expect(calls.exports[0].has('list_id')).toBe(false)

    server.use(http.get(`${API}/api/v1/contacts/export`, () => problem(429, 'rate_limited')))
    await user.click(screen.getByRole('button', { name: 'Export CSV' }))
    expect(await screen.findByRole('alert')).toBeInTheDocument()
  })
})
