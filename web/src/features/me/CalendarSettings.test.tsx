import { screen, waitFor } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import { afterEach } from 'vitest'
import { API, preferencesFixture } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { CalendarSettings } from './CalendarSettings'

function language(tag: string) {
  Object.defineProperty(window.navigator, 'language', { configurable: true, value: tag })
}

function mockApi(over: Parameters<typeof preferencesFixture>[0] = {}, failPut = false) {
  let prefs = preferencesFixture({ week_starts_on: null, work_days: null, ...over })
  const updates: Record<string, unknown>[] = []
  server.use(
    http.get(`${API}/api/v1/me/preferences`, () => HttpResponse.json(prefs)),
    http.put(`${API}/api/v1/me/preferences`, async ({ request }) => {
      const body = (await request.json()) as Record<string, unknown>
      updates.push(body)
      if (failPut) return HttpResponse.json({ code: 'internal', status: 500, title: 'x' }, { status: 500 })
      prefs = { ...prefs, ...body }
      return HttpResponse.json(prefs)
    }),
  )
  return updates
}

const firstDay = () => screen.findByRole('combobox', { name: 'First day of the week' })
const workDays = () => screen.findByRole('combobox', { name: 'Work days' })

afterEach(() => {
  Reflect.deleteProperty(window.navigator, 'language')
})

it('shows both settings with what automatic means here', async () => {
  language('en-US')
  mockApi()
  renderApp(<CalendarSettings />)
  expect(await screen.findByRole('heading', { name: 'Calendar' })).toBeInTheDocument()
  expect(screen.getByText('These are your own settings, in every workspace.')).toBeInTheDocument()
  expect(await firstDay()).toHaveTextContent('Automatic (Sunday)')
  expect(await workDays()).toHaveTextContent('Automatic (Monday to Friday)')
})

it('names a non-Monday-to-Friday automatic work week day by day', async () => {
  language('ar-EG')
  mockApi()
  renderApp(<CalendarSettings />)
  expect(await firstDay()).toHaveTextContent('Automatic (Saturday)')
  expect(await workDays()).toHaveTextContent('Automatic (Sunday, Monday, Tuesday, Wednesday, Thursday)')
})

it('picking a first day sends only that setting', async () => {
  language('en-US')
  const updates = mockApi()
  const user = userEvent.setup()
  renderApp(<CalendarSettings />)
  await user.click(await firstDay())
  await user.click(await screen.findByRole('option', { name: 'Saturday' }))
  await waitFor(() => {
    expect(updates).toContainEqual({ week_starts_on: 'saturday' })
  })
})

it('picking Automatic again sends null', async () => {
  language('en-US')
  const updates = mockApi()
  const user = userEvent.setup()
  renderApp(<CalendarSettings />)
  const select = await firstDay()
  await user.click(select)
  await user.click(await screen.findByRole('option', { name: 'Saturday' }))
  await waitFor(() => {
    expect(updates).toContainEqual({ week_starts_on: 'saturday' })
  })
  await user.click(select)
  await user.click(await screen.findByRole('option', { name: 'Automatic (Sunday)' }))
  await waitFor(() => {
    expect(updates.at(-1)).toEqual({ week_starts_on: null })
  })
})

it('Choosing days shows the automatic days as checkboxes without saving yet', async () => {
  language('en-US')
  const updates = mockApi()
  const user = userEvent.setup()
  renderApp(<CalendarSettings />)
  await user.click(await workDays())
  await user.click(await screen.findByRole('option', { name: 'Choose days' }))
  const boxes = await screen.findAllByRole('checkbox')
  expect(boxes).toHaveLength(7)
  for (const day of ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday']) {
    expect(screen.getByRole('checkbox', { name: day })).toBeChecked()
  }
  expect(screen.getByRole('checkbox', { name: 'Saturday' })).not.toBeChecked()
  expect(screen.getByRole('checkbox', { name: 'Sunday' })).not.toBeChecked()
  expect(updates).toEqual([])
})

it('turning a work day off sends the remaining days', async () => {
  language('en-US')
  const updates = mockApi()
  const user = userEvent.setup()
  renderApp(<CalendarSettings />)
  await user.click(await workDays())
  await user.click(await screen.findByRole('option', { name: 'Choose days' }))
  await user.click(await screen.findByRole('checkbox', { name: 'Friday' }))
  await waitFor(() => {
    expect(updates).toContainEqual({ work_days: ['monday', 'tuesday', 'wednesday', 'thursday'] })
  })
})

it('two quick toggles build on the latest choice and send complete sets', async () => {
  language('en-US')
  let prefs = preferencesFixture({ week_starts_on: null, work_days: null })
  const updates: Record<string, unknown>[] = []
  const pending: (() => void)[] = []
  server.use(
    http.get(`${API}/api/v1/me/preferences`, () => HttpResponse.json(prefs)),
    http.put(`${API}/api/v1/me/preferences`, async ({ request }) => {
      const body = (await request.json()) as Record<string, unknown>
      updates.push(body)
      await new Promise<void>((resolve) => {
        pending.push(resolve)
      })
      prefs = { ...prefs, ...body }
      return HttpResponse.json(prefs)
    }),
  )
  const user = userEvent.setup()
  renderApp(<CalendarSettings />)
  await user.click(await workDays())
  await user.click(await screen.findByRole('option', { name: 'Choose days' }))
  await user.click(await screen.findByRole('checkbox', { name: 'Friday' }))
  await user.click(screen.getByRole('checkbox', { name: 'Thursday' }))
  expect(screen.getByRole('checkbox', { name: 'Friday' })).not.toBeChecked()
  expect(screen.getByRole('checkbox', { name: 'Thursday' })).not.toBeChecked()
  await waitFor(() => {
    expect(updates).toEqual([{ work_days: ['monday', 'tuesday', 'wednesday', 'thursday'] }])
  })
  pending.shift()?.()
  await waitFor(() => {
    expect(updates).toHaveLength(2)
  })
  expect(updates[1]).toEqual({ work_days: ['monday', 'tuesday', 'wednesday'] })
  pending.shift()?.()
})

it('choosing days and then Automatic with no saved work days sends nothing', async () => {
  language('en-US')
  const updates = mockApi()
  const user = userEvent.setup()
  renderApp(<CalendarSettings />)
  await user.click(await workDays())
  await user.click(await screen.findByRole('option', { name: 'Choose days' }))
  await user.click(await workDays())
  await user.click(await screen.findByRole('option', { name: 'Automatic (Monday to Friday)' }))
  await waitFor(() => {
    expect(screen.queryByRole('checkbox', { name: 'Monday' })).toBeNull()
  })
  expect(updates).toEqual([])
})

it('shows an error when preferences fail to load', async () => {
  language('en-US')
  server.use(
    http.get(`${API}/api/v1/me/preferences`, () =>
      HttpResponse.json({ code: 'internal', status: 500, title: 'x' }, { status: 500 }),
    ),
  )
  renderApp(<CalendarSettings />)
  expect(await screen.findByRole('alert')).toHaveTextContent(/went wrong/i)
})

it('the last checked work day cannot be unchecked', async () => {
  language('en-US')
  mockApi({ work_days: ['friday'] })
  renderApp(<CalendarSettings />)
  expect(await screen.findByRole('checkbox', { name: 'Friday' })).toBeDisabled()
})

it('a failed save shows the error and keeps the old value', async () => {
  language('en-US')
  const updates = mockApi({}, true)
  const user = userEvent.setup()
  renderApp(<CalendarSettings />)
  const select = await firstDay()
  await user.click(select)
  await user.click(await screen.findByRole('option', { name: 'Saturday' }))
  expect(updates).toContainEqual({ week_starts_on: 'saturday' })
  expect(await screen.findByRole('alert')).toHaveTextContent(/went wrong/i)
  expect(select).toHaveTextContent('Automatic (Sunday)')
})
