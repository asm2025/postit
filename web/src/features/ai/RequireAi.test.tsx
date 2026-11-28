import { screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { Route, Routes } from 'react-router'
import { aiPresetFixture } from '@/test/aiFixtures'
import { API } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { RequireAi } from './RequireAi'

function app() {
  return (
    <Routes>
      <Route element={<RequireAi />}>
        <Route path="/ai" element={<p>ai pages</p>} />
      </Route>
    </Routes>
  )
}

describe('RequireAi', () => {
  it('a server that cannot answer says so and can be asked again', async () => {
    let down = true
    server.use(
      http.get(`${API}/api/v1/ai/presets`, () =>
        down
          ? HttpResponse.json({ code: 'unavailable', status: 503 }, { status: 503 })
          : HttpResponse.json([aiPresetFixture()]),
      ),
    )
    renderApp(app(), { route: '/ai' })
    const retry = await screen.findByRole('button', { name: 'Try again' })
    expect(screen.queryByText('ai pages')).toBeNull()

    down = false
    await userEvent.setup().click(retry)
    expect(await screen.findByText('ai pages')).toBeInTheDocument()
  })

  it('a server without AI is not found, with no retry', async () => {
    server.use(http.get(`${API}/api/v1/ai/presets`, () => HttpResponse.json({ code: 'not_found' }, { status: 404 })))
    renderApp(app(), { route: '/ai' })
    expect(await screen.findByRole('link')).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Try again' })).toBeNull()
  })
})
