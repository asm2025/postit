import { screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { vi } from 'vitest'
import { accountFixture, API, platformFixture } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { AccountPicker } from './AccountPicker'

const accounts = [
  accountFixture({ id: 'a1', display_name: 'Shop', platform: 'p1' }),
  accountFixture({ id: 'a2', display_name: 'Café', platform: 'p1', status: 'needs_reconnect' }),
]

describe.each(['ltr', 'rtl'] as const)('AccountPicker disabled rows (%s)', (dir) => {
  beforeEach(() => {
    document.documentElement.dir = dir
    server.use(http.get(`${API}/api/v1/platforms`, () => HttpResponse.json([platformFixture('p1', 'Chirper')])))
  })
  afterEach(() => {
    document.documentElement.dir = 'ltr'
  })

  it('shows the reason beside a disabled account and cannot pick it', async () => {
    const onChange = vi.fn()
    const user = userEvent.setup()
    renderApp(
      <AccountPicker
        value={[]}
        accounts={accounts}
        onChange={onChange}
        disabled={(a) => (a.status === 'active' ? null : 'Needs reconnecting')}
      />,
    )

    const café = await screen.findByRole('checkbox', { name: 'Café' })
    expect(café).toBeDisabled()
    expect(café).toHaveAccessibleDescription('Needs reconnecting')
    await user.click(café)
    expect(onChange).not.toHaveBeenCalled()
    await user.click(screen.getByRole('checkbox', { name: 'Shop' }))
    expect(onChange).toHaveBeenCalledWith(['a1'])
  })
})
