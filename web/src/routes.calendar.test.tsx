import { screen } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { Outlet } from 'react-router'
import { renderRouted } from '@/test/render'
import { pageRoutes } from './routes'

// A chunk that is gone after a deployment: the import itself fails.
vi.mock('@/features/calendar/CalendarPage', () => {
  throw new TypeError('Failed to fetch dynamically imported module')
})

afterEach(() => {
  vi.unstubAllGlobals()
  vi.restoreAllMocks()
})

it('a calendar page that cannot be loaded keeps the shell and offers a reload', async () => {
  vi.spyOn(console, 'error').mockImplementation(() => undefined)
  const calendar = pageRoutes.find((route) => route.path === 'calendar')!
  renderRouted(
    [
      {
        path: '/',
        element: (
          <>
            <nav>The shell</nav>
            <Outlet />
          </>
        ),
        children: [calendar],
      },
    ],
    { route: '/calendar' },
  )
  expect(await screen.findByText('This page could not be loaded. Reload to try again.')).toBeInTheDocument()
  expect(screen.getByText('The shell')).toBeInTheDocument()
  const reload = vi.fn()
  vi.stubGlobal('location', { reload })
  await userEvent.setup().click(screen.getByRole('button', { name: 'Reload' }))
  expect(reload).toHaveBeenCalledTimes(1)
})
