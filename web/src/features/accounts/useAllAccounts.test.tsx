import { screen } from '@testing-library/react'
import { http, HttpResponse } from 'msw'
import { accountFixture, API } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { server } from '@/test/server'
import { useAllAccounts } from './queries'

function Count({ includeDisconnected }: { includeDisconnected?: boolean }) {
  const all = useAllAccounts({ includeDisconnected })
  return <p>{all.data ? `accounts: ${String(all.data.length)}` : 'loading'}</p>
}

describe('useAllAccounts', () => {
  it('fetches every page', async () => {
    const asked: string[] = []
    server.use(
      http.get(`${API}/api/v1/accounts`, ({ request }) => {
        const url = new URL(request.url)
        asked.push(`${url.searchParams.get('page') ?? ''}/${url.searchParams.get('page_size') ?? ''}`)
        const page = Number(url.searchParams.get('page'))
        const data = Array.from({ length: page === 1 ? 100 : 1 }, (_, i) =>
          accountFixture({ id: `a${String(page)}-${String(i)}` }),
        )
        return HttpResponse.json({ data, page, page_size: 100, total: 101 })
      }),
    )
    renderApp(<Count />)

    expect(await screen.findByText('accounts: 101')).toBeInTheDocument()
    expect(asked).toEqual(['1/100', '2/100'])
  })

  it('asks for disconnected accounts only when told to', async () => {
    const asked: (string | null)[] = []
    server.use(
      http.get(`${API}/api/v1/accounts`, ({ request }) => {
        asked.push(new URL(request.url).searchParams.get('include_disconnected'))
        return HttpResponse.json({ data: [accountFixture()], page: 1, page_size: 100, total: 1 })
      }),
    )
    renderApp(<Count includeDisconnected />)

    expect(await screen.findByText('accounts: 1')).toBeInTheDocument()
    expect(asked).toEqual(['true'])
  })
})
