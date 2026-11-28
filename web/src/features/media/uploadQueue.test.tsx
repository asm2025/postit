import { QueryClientProvider } from '@tanstack/react-query'
import { act, renderHook, waitFor } from '@testing-library/react'
import type { ReactNode } from 'react'
import { ApiContext } from '@/api/ApiContext'
import { createApiClient } from '@/api/client'
import { createQueryClient } from '@/api/queryClient'
import { API } from '@/test/fixtures'
import { mockUploadServer } from '@/test/uploadServer'
import { setActAs } from '@/workspace/store'
import { wsKey } from '@/workspace/keys'
import { findUpload } from './uploadStore'
import { useUploadQueue } from './uploadQueue'

const api = createApiClient(API, {
  getAccessToken: () => 'test-token',
  renew: () => Promise.resolve(null),
  signOut: () => undefined,
})

function setup() {
  const queryClient = createQueryClient({ retry: false })
  const wrapper = ({ children }: { children: ReactNode }) => (
    <QueryClientProvider client={queryClient}>
      <ApiContext.Provider value={api}>{children}</ApiContext.Provider>
    </QueryClientProvider>
  )
  return { queryClient, ...renderHook(() => useUploadQueue(), { wrapper }) }
}

const file = (name: string, size = 8) => new File([new Uint8Array(size)], name, { lastModified: 5 })

beforeEach(() => {
  sessionStorage.clear()
})

describe('useUploadQueue', () => {
  it('runs one upload at a time', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    const { result } = setup()

    act(() => {
      result.current.add([file('one.png'), file('two.png')])
    })

    await waitFor(() => {
      expect(result.current.items.map((i) => i.state)).toEqual(['done', 'done'])
    })
    expect(s.calls.events).toEqual(['start:one.png', 'complete:up-1', 'start:two.png', 'complete:up-2'])
  })

  it('a finished upload refreshes the media list of its workspace', async () => {
    mockUploadServer({ chunkMax: 4 })
    const { result, queryClient } = setup()
    const spy = vi.spyOn(queryClient, 'invalidateQueries')

    act(() => {
      result.current.add([file('one.png')])
    })

    await waitFor(() => {
      expect(result.current.items[0]?.state).toBe('done')
    })
    expect(spy).toHaveBeenCalledWith({ queryKey: wsKey(null, 'media') })
  })

  it('cancel deletes the started session', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.faults.put.push('hang')
    const { result } = setup()
    act(() => {
      result.current.add([file('one.png')])
    })
    await waitFor(() => {
      expect(s.calls.put).toHaveLength(1)
    })
    const id = result.current.items[0]?.id ?? ''

    await act(async () => {
      await result.current.cancel(id)
    })

    expect(s.calls.deleted).toEqual(['up-1'])
    expect(result.current.items).toEqual([])
    expect(findUpload(null, file('one.png'))).toBeNull()
  })

  it('a workspace switch stops the upload and never starts one in the other workspace', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.faults.put.push('hang')
    const { result } = setup()
    act(() => {
      result.current.add([file('one.png'), file('two.png')])
    })
    await waitFor(() => {
      expect(s.calls.put).toHaveLength(1)
    })

    act(() => {
      setActAs('owner-b')
    })

    await waitFor(() => {
      expect(result.current.items.map((i) => i.state)).toEqual(['stalled', 'stalled'])
    })
    await new Promise((resolve) => setTimeout(resolve, 50))
    expect(s.calls.start).toHaveLength(1)
    expect(s.calls.put).toHaveLength(1)
    // Nothing of workspace A was sent as workspace B, and the session stays for A.
    expect(s.calls.put.every((p) => p.owner === null)).toBe(true)
    expect(findUpload(null, file('one.png'))?.sessionId).toBe('up-1')

    // From workspace B the items of A cannot be resumed.
    act(() => {
      result.current.retry(result.current.items[0]?.id ?? '')
    })
    expect(result.current.items[0]?.state).toBe('stalled')
    await new Promise((resolve) => setTimeout(resolve, 50))
    expect(s.calls.put).toHaveLength(1)

    // Back in A, retry resumes from where the session stands.
    act(() => {
      setActAs(null)
    })
    act(() => {
      result.current.retry(result.current.items[0]?.id ?? '')
      result.current.retry(result.current.items[1]?.id ?? '')
    })
    await waitFor(() => {
      expect(result.current.items.map((i) => i.state)).toEqual(['done', 'done'])
    })
  })

  it('a failed upload keeps its error and can be retried', async () => {
    const s = mockUploadServer({ chunkMax: 4 })
    s.faults.put.push(413)
    const { result } = setup()

    act(() => {
      result.current.add([file('one.png')])
    })
    await waitFor(() => {
      expect(result.current.items[0]?.state).toBe('failed')
    })

    act(() => {
      result.current.retry(result.current.items[0]?.id ?? '')
    })
    await waitFor(() => {
      expect(result.current.items[0]?.state).toBe('done')
    })
  })
})
