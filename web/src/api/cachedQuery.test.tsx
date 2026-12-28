import { QueryClient, QueryClientProvider, useQuery } from '@tanstack/react-query'
import { act, render, screen, waitFor } from '@testing-library/react'
import { useState, type ReactElement } from 'react'
import { afterEach, expect, test, vi } from 'vitest'
import { useCachedQuery } from './cachedQuery'

const KEY = ['thing', 'one']

afterEach(() => {
  vi.restoreAllMocks()
})

/** The page's own query, which fetches. */
function Page({ load }: { load: () => Promise<string> }): ReactElement {
  const q = useQuery({ queryKey: KEY, retry: false, queryFn: load })
  return <p data-testid="page">{q.isError ? `error: ${q.error.message}` : (q.data ?? 'loading')}</p>
}

/** A reader that re-renders on its own (as the shell does on hover), so it is the last observer to set options. */
function Reader({ bump }: { bump: (f: () => void) => void }): ReactElement {
  const [, set] = useState(0)
  bump(() => {
    set((n) => n + 1)
  })
  const q = useCachedQuery<string>(KEY)
  return <p data-testid="reader">{q.data ?? 'none'}</p>
}

test('a cache reader that re-renders last does not take the query function away from the page', async () => {
  const client = new QueryClient()
  let fetches = 0
  const load = () => {
    fetches += 1
    return Promise.resolve(`v${String(fetches)}`)
  }
  let rerenderReader: () => void = () => undefined
  render(
    <QueryClientProvider client={client}>
      <Page load={load} />
      <Reader
        bump={(f) => {
          rerenderReader = f
        }}
      />
    </QueryClientProvider>,
  )
  await waitFor(() => {
    expect(screen.getByTestId('reader').textContent).toBe('v1')
  })

  act(() => {
    rerenderReader()
  })
  await act(() => client.invalidateQueries({ queryKey: ['thing'] }))

  await waitFor(() => {
    expect(screen.getByTestId('page').textContent).toBe('v2')
  })
  expect(screen.getByTestId('reader').textContent).toBe('v2')
  expect(fetches).toBe(2)
})

test('a cache reader logs no error, before or after the page loads the query', async () => {
  const error = vi.spyOn(console, 'error').mockImplementation(() => undefined)
  const client = new QueryClient()
  render(
    <QueryClientProvider client={client}>
      <Reader bump={() => undefined} />
      <Page load={() => Promise.resolve('v1')} />
    </QueryClientProvider>,
  )
  await waitFor(() => {
    expect(screen.getByTestId('reader').textContent).toBe('v1')
  })
  expect(error.mock.calls).toEqual([])
})

test('a cache reader reports the page query failing', async () => {
  vi.spyOn(console, 'error').mockImplementation(() => undefined)
  function Status() {
    return <p data-testid="status">{useCachedQuery<string>(KEY).isError ? 'failed' : 'fine'}</p>
  }
  render(
    <QueryClientProvider client={new QueryClient()}>
      <Status />
      <Page load={() => Promise.reject(new Error('gone'))} />
    </QueryClientProvider>,
  )
  await waitFor(() => {
    expect(screen.getByTestId('status').textContent).toBe('failed')
  })
})

test('a cache reader follows its key and drops what is removed from the cache', async () => {
  const client = new QueryClient()
  client.setQueryData(['thing', 'a'], 'A')
  client.setQueryData(['thing', 'b'], 'B')
  function Named({ name }: { name: string }) {
    return <p data-testid="named">{useCachedQuery<string>(['thing', name]).data ?? 'none'}</p>
  }
  const at = (name: string) => (
    <QueryClientProvider client={client}>
      <Named name={name} />
    </QueryClientProvider>
  )
  const { rerender } = render(at('a'))
  expect(screen.getByTestId('named').textContent).toBe('A')
  rerender(at('b'))
  expect(screen.getByTestId('named').textContent).toBe('B')
  act(() => {
    client.setQueryData(['thing', 'b'], 'B2')
  })
  await waitFor(() => {
    expect(screen.getByTestId('named').textContent).toBe('B2')
  })
  client.removeQueries({ queryKey: ['thing'] })
  await waitFor(() => {
    expect(screen.getByTestId('named').textContent).toBe('none')
  })
})

test('a cache reader alone never fetches', async () => {
  const client = new QueryClient()
  render(
    <QueryClientProvider client={client}>
      <Reader bump={() => undefined} />
    </QueryClientProvider>,
  )
  await act(() => client.invalidateQueries({ queryKey: ['thing'] }))
  expect(screen.getByTestId('reader').textContent).toBe('none')
  expect(client.getQueryState(KEY)).toBeUndefined()
})
