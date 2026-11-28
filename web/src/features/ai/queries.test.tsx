import { useQueryClient } from '@tanstack/react-query'
import { act, screen, waitFor } from '@testing-library/react'
import { http, HttpResponse } from 'msw'
import { StrictMode } from 'react'
import { aiModelListFixture, aiOwnerProviderFixture, aiPresetFixture } from '@/test/aiFixtures'
import { API } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { presetName, useAiAvailable, useAiModels, useAiPresets, useAiProviders } from './queries'

const OWNER = '00000000-0000-7000-8000-0000000000aa'

function Available() {
  const available = useAiAvailable()
  return <p>{available === undefined ? 'unknown' : available ? 'available' : 'absent'}</p>
}

describe('useAiAvailable', () => {
  it('ai is unavailable on a 404 from presets and unknown while loading', async () => {
    let answer: () => void = () => undefined
    const gate = new Promise<void>((resolve) => {
      answer = resolve
    })
    server.use(
      http.get(`${API}/api/v1/ai/presets`, async () => {
        await gate
        return HttpResponse.json({ code: 'not_found' }, { status: 404 })
      }),
    )
    renderApp(<Available />)
    expect(await screen.findByText('unknown')).toBeInTheDocument()
    answer()
    expect(await screen.findByText('absent')).toBeInTheDocument()
  })

  it('is available on a 200', async () => {
    server.use(http.get(`${API}/api/v1/ai/presets`, () => HttpResponse.json([aiPresetFixture()])))
    renderApp(<Available />)
    expect(await screen.findByText('available')).toBeInTheDocument()
  })

  it('stays unknown on any other error', async () => {
    let calls = 0
    server.use(
      http.get(`${API}/api/v1/ai/presets`, () => {
        calls += 1
        return HttpResponse.json({ code: 'internal' }, { status: 500 })
      }),
    )
    renderApp(<Available />)
    await waitFor(() => {
      expect(calls).toBeGreaterThan(0)
    })
    expect(screen.getByText('unknown')).toBeInTheDocument()
  })
})

function Presets() {
  const presets = useAiPresets()
  return <p>{presets.data ? `presets: ${presets.data.map((p) => p.key).join(',')}` : 'loading'}</p>
}

describe('useAiPresets', () => {
  it('presets are fetched without act-as and shared across workspaces', async () => {
    const headers: (string | null)[] = []
    server.use(
      http.get(`${API}/api/v1/ai/presets`, ({ request }) => {
        headers.push(request.headers.get('x-postit-act-as'))
        return HttpResponse.json([aiPresetFixture({ key: 'one' })])
      }),
    )
    renderApp(<Presets />, { actAs: OWNER })
    expect(await screen.findByText('presets: one')).toBeInTheDocument()
    expect(headers).toEqual([null])
  })
})

function Providers() {
  const providers = useAiProviders()
  const qc = useQueryClient()
  const keys = qc
    .getQueryCache()
    .findAll()
    .map((q) => JSON.stringify(q.queryKey))
    .join('|')
  return (
    <div>
      <p>{providers.data ? `providers: ${providers.data.map((p) => p.name).join(',')}` : 'loading'}</p>
      <p>{`keys: ${keys}`}</p>
    </div>
  )
}

describe('useAiProviders', () => {
  it('providers are workspace-scoped', async () => {
    const headers: (string | null)[] = []
    server.use(
      http.get(`${API}/api/v1/ai/providers`, ({ request }) => {
        headers.push(request.headers.get('x-postit-act-as'))
        return HttpResponse.json([aiOwnerProviderFixture({ name: 'Mine' })])
      }),
    )
    renderApp(<Providers />, { actAs: OWNER })
    expect(await screen.findByText('providers: Mine')).toBeInTheDocument()
    expect(headers).toEqual([OWNER])
    expect(screen.getByText(new RegExp(`\\["ws","${OWNER}","ai","providers"\\]`))).toBeInTheDocument()
  })
})

function Models({ id, enabled = true }: { id: string; enabled?: boolean }) {
  const models = useAiModels(id, { enabled })
  return <p>{models.data ? `models: ${String(models.data.models.length)}` : models.fetchStatus}</p>
}

describe('useAiModels', () => {
  it('models do not refetch on focus or remount', async () => {
    let calls = 0
    server.use(
      http.get(`${API}/api/v1/ai/providers/p1/models`, () => {
        calls += 1
        return HttpResponse.json(aiModelListFixture())
      }),
    )
    function Twice() {
      return (
        <>
          <Models id="p1" />
          <Models id="p1" />
        </>
      )
    }
    renderApp(
      <StrictMode>
        <Twice />
      </StrictMode>,
    )
    await waitFor(() => {
      expect(screen.getAllByText('models: 1')).toHaveLength(2)
    })
    await act(async () => {
      window.dispatchEvent(new Event('focus'))
      window.dispatchEvent(new Event('online'))
      document.dispatchEvent(new Event('visibilitychange'))
      await Promise.resolve()
    })
    expect(calls).toBe(1)
  })

  it('does not retry a 429', async () => {
    let calls = 0
    server.use(
      http.get(`${API}/api/v1/ai/providers/p1/models`, () => {
        calls += 1
        return HttpResponse.json({ code: 'rate_limited' }, { status: 429, headers: { 'Retry-After': '5' } })
      }),
    )
    renderApp(<Models id="p1" />)
    await waitFor(() => {
      expect(calls).toBe(1)
    })
    await act(async () => {
      await new Promise((r) => setTimeout(r, 60))
    })
    expect(calls).toBe(1)
  })

  it('does nothing until enabled', async () => {
    let calls = 0
    server.use(
      http.get(`${API}/api/v1/ai/providers/p1/models`, () => {
        calls += 1
        return HttpResponse.json(aiModelListFixture())
      }),
    )
    renderApp(<Models id="p1" enabled={false} />)
    expect(await screen.findByText('idle')).toBeInTheDocument()
    expect(calls).toBe(0)
  })
})

describe('presetName', () => {
  it('presetName falls back to custom', () => {
    const presets = [aiPresetFixture({ key: 'one', name: 'One AI' })]
    expect(presetName({ preset: 'one' }, presets)).toBe('One AI')
    expect(presetName({ preset: 'custom' }, presets)).toBe('Custom provider')
    expect(presetName({ preset: 'one' }, undefined)).toBe('Custom provider')
  })
})
