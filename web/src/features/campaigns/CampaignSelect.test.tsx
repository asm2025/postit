import { screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { vi } from 'vitest'
import { API } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { CampaignSelect } from './CampaignSelect'
import type { Campaign } from './queries'

const row = (id: string, name: string, archived = false): Campaign => ({
  id,
  name,
  archived,
  created_at: '2030-01-01T00:00:00Z',
  updated_at: '2030-01-01T00:00:00Z',
})

beforeEach(() => {
  server.use(
    http.get(`${API}/api/v1/campaigns`, () =>
      HttpResponse.json({
        data: [row('c1', 'Spring'), row('c2', 'Winter', true), row('c3', 'Old news', true)],
        page: 1,
        page_size: 100,
        total: 3,
      }),
    ),
  )
})

describe('CampaignSelect', () => {
  it('offers active campaigns and no campaign', async () => {
    const onChange = vi.fn()
    const user = userEvent.setup()
    renderApp(<CampaignSelect value={null} onChange={onChange} />)

    await user.click(await screen.findByRole('combobox', { name: 'Campaign' }))
    expect(await screen.findByRole('option', { name: 'Spring' })).toBeInTheDocument()
    expect(screen.queryByRole('option', { name: 'Winter' })).toBeNull()
    await user.click(screen.getByRole('option', { name: 'Spring' }))
    expect(onChange).toHaveBeenCalledWith('c1')
  })

  it('keeps an archived campaign in the list while it is the current value', async () => {
    const user = userEvent.setup()
    renderApp(<CampaignSelect value="c2" onChange={() => undefined} />)

    await user.click(await screen.findByRole('combobox', { name: 'Campaign' }))
    expect(await screen.findByRole('option', { name: 'Winter' })).toBeInTheDocument()
    expect(screen.queryByRole('option', { name: 'Old news' })).toBeNull()
  })

  it('clears to null', async () => {
    const onChange = vi.fn()
    const user = userEvent.setup()
    renderApp(<CampaignSelect value="c1" onChange={onChange} />)

    await user.click(await screen.findByRole('combobox', { name: 'Campaign' }))
    await user.click(await screen.findByRole('option', { name: 'No campaign' }))
    expect(onChange).toHaveBeenCalledWith(null)
  })
})
