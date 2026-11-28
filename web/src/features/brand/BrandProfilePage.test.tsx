import { screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { API, delegatedWorkspaceFixture, ownWorkspaceFixture } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { BrandProfilePage } from './BrandProfilePage'
import type { BrandProfile } from './queries'

const empty: BrandProfile = {
  description: '',
  audience: '',
  offerings: '',
  avoid_words: [],
  examples: [],
  default_language: null,
}

function mockProfile(profile: BrandProfile = empty) {
  const puts: unknown[] = []
  server.use(
    http.get(`${API}/api/v1/brand-profile`, () => HttpResponse.json(profile)),
    http.put(`${API}/api/v1/brand-profile`, async ({ request }) => {
      const body = (await request.json()) as Record<string, unknown>
      puts.push(body)
      return HttpResponse.json({ ...body, id: 'b1', updated_at: '2030-01-01T00:00:00Z' })
    }),
  )
  return puts
}

describe('BrandProfilePage', () => {
  it('saves every field', async () => {
    const puts = mockProfile()
    const user = userEvent.setup()
    renderApp(<BrandProfilePage />)

    await user.type(await screen.findByLabelText('What your business does'), 'We bake bread')
    await user.type(screen.getByLabelText('Who you write for'), 'Neighbors')
    await user.type(screen.getByLabelText('What you offer'), 'Sourdough')
    const avoid = screen.getByRole('textbox', { name: 'Words to avoid' })
    await user.type(avoid, 'cheap{Enter}')
    await user.type(avoid, 'best,')
    await user.click(screen.getByRole('button', { name: 'Add example' }))
    await user.type(screen.getByLabelText('Example 1'), 'Fresh loaves at 8!')
    await user.click(screen.getByRole('button', { name: 'Save' }))

    await waitFor(() => {
      expect(puts).toEqual([
        {
          description: 'We bake bread',
          audience: 'Neighbors',
          offerings: 'Sourdough',
          avoid_words: ['cheap', 'best'],
          default_language: null,
          examples: ['Fresh loaves at 8!'],
        },
      ])
    })
    expect(await screen.findByText('Saved.')).toBeInTheDocument()
  })

  it('sets the default language and clears it again', async () => {
    const puts = mockProfile({ ...empty, default_language: 'en-US' })
    const user = userEvent.setup()
    renderApp(<BrandProfilePage />)

    await user.click(await screen.findByRole('combobox', { name: 'Default language' }))
    await user.click(await screen.findByRole('option', { name: 'None' }))
    await user.click(screen.getByRole('button', { name: 'Save' }))

    await waitFor(() => {
      expect(puts).toHaveLength(1)
    })
    expect((puts[0] as { default_language: unknown }).default_language).toBeNull()
  })

  it('the sixth example is refused by the button', async () => {
    mockProfile({ ...empty, examples: ['1', '2', '3', '4', '5'] })
    renderApp(<BrandProfilePage />)

    expect(await screen.findByRole('button', { name: 'Add example' })).toBeDisabled()
  })

  it('removes an example and a word', async () => {
    const puts = mockProfile({ ...empty, examples: ['one', 'two'], avoid_words: ['x'] })
    const user = userEvent.setup()
    renderApp(<BrandProfilePage />)

    await user.click(await screen.findByRole('button', { name: 'Remove example 1' }))
    await user.click(screen.getByRole('button', { name: 'Remove x' }))
    await user.click(screen.getByRole('button', { name: 'Save' }))

    await waitFor(() => {
      expect(puts).toHaveLength(1)
    })
    expect(puts[0]).toMatchObject({ examples: ['two'], avoid_words: [] })
  })

  it('a view-level grant reads the profile and cannot change it', async () => {
    mockProfile({ ...empty, description: 'We bake bread', examples: ['one'] })
    renderApp(<BrandProfilePage />, {
      actAs: 'owner-1',
      workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture('owner-1', { level: 'view' })],
    })

    expect(await screen.findByLabelText('What your business does')).toBeDisabled()
    expect(screen.queryByRole('button', { name: 'Save' })).toBeNull()
    expect(screen.queryByRole('button', { name: 'Add example' })).toBeNull()
  })

  it('keeps what a person wrote in its own direction', async () => {
    mockProfile()
    renderApp(<BrandProfilePage />)

    expect(await screen.findByLabelText('What your business does')).toHaveAttribute('dir', 'auto')
    expect(screen.getByLabelText('Who you write for')).toHaveAttribute('dir', 'auto')
  })
})
