import { screen, waitFor } from '@testing-library/react'
import { http, HttpResponse } from 'msw'
import { afterEach, beforeEach, vi } from 'vitest'
import { API, preferencesFixture } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { useAdoptTimeZone } from './useAdoptTimeZone'
import { usePreferences } from './usePreferences'

let puts: Record<string, unknown>[] = []

function Probe() {
  useAdoptTimeZone()
  const prefs = usePreferences()
  return <output data-testid="loaded">{prefs.data ? 'ready' : 'loading'}</output>
}

function browserIn(zone: string | null) {
  vi.spyOn(Intl.DateTimeFormat.prototype, 'resolvedOptions').mockReturnValue({
    timeZone: zone ?? '',
  } as Intl.ResolvedDateTimeFormatOptions)
}

function mockApi(over: Parameters<typeof preferencesFixture>[0] = {}, status = 200) {
  const prefs = preferencesFixture({ timezone: null, setup_completed_at: '2026-11-01T10:00:00Z', ...over })
  server.use(
    http.get(`${API}/api/v1/me/preferences`, () => HttpResponse.json(prefs)),
    http.put(`${API}/api/v1/me/preferences`, async ({ request }) => {
      const body = (await request.json()) as Record<string, unknown>
      puts.push(body)
      if (status >= 400) return HttpResponse.json({ code: 'internal', status, title: 'x' }, { status })
      return HttpResponse.json({ ...prefs, ...body })
    }),
  )
}

const loaded = async () => {
  await waitFor(() => {
    expect(screen.getByTestId('loaded')).toHaveTextContent('ready')
  })
}

const settle = async () => {
  await new Promise((resolve) => setTimeout(resolve, 30))
}

beforeEach(() => {
  puts = []
})

afterEach(() => {
  vi.restoreAllMocks()
})

it('saves the browser zone once when none is saved and setup is finished', async () => {
  browserIn('America/Chicago')
  mockApi()
  renderApp(<Probe />)
  await loaded()
  await waitFor(() => {
    expect(puts).toEqual([{ device_timezone: 'America/Chicago' }])
  })
  await settle()
  expect(puts).toHaveLength(1)
})

it.each(['UTC', 'Europe/Paris'])('never replaces a saved zone (%s)', async (zone) => {
  browserIn('America/Chicago')
  mockApi({ timezone: zone })
  renderApp(<Probe />)
  await loaded()
  await settle()
  expect(puts).toEqual([])
})

it('waits while setup is unfinished', async () => {
  browserIn('America/Chicago')
  mockApi({ setup_completed_at: null })
  renderApp(<Probe />)
  await loaded()
  await settle()
  expect(puts).toEqual([])
})

it('does nothing without a browser zone', async () => {
  browserIn(null)
  mockApi()
  renderApp(<Probe />)
  await loaded()
  await settle()
  expect(puts).toEqual([])
})

it('a failed save shows nothing and is not repeated until the next load', async () => {
  browserIn('America/Chicago')
  mockApi({}, 500)
  const first = renderApp(<Probe />)
  await loaded()
  await waitFor(() => {
    expect(puts).toHaveLength(1)
  })
  expect(screen.queryByRole('alert')).toBeNull()
  await settle()
  expect(puts).toHaveLength(1)

  first.unmount()
  renderApp(<Probe />)
  await waitFor(() => {
    expect(puts).toHaveLength(2)
  })
})
