import { screen, within } from '@testing-library/react'
import { http, HttpResponse } from 'msw'
import { Outlet, type RouteObject } from 'react-router'
import { Shell } from '@/components/Shell'
import { pageRoutes } from '@/routes'
import { API, meFixture } from '@/test/fixtures'
import { renderRouted } from '@/test/render'
import { server } from '@/test/server'

/** The real route table with every page swapped for a stub, so only the shell and the trail run. */
function stubbed(routes: RouteObject[]): RouteObject[] {
  return routes.map((r) => {
    if (r.children) return { ...r, element: <Outlet />, children: stubbed(r.children) }
    return { ...r, element: <div>page body</div> }
  })
}

async function visit(route: string) {
  server.use(http.get(`${API}/api/v1/me`, () => HttpResponse.json(meFixture({ role: 'admin' }))))
  renderRouted([{ element: <Shell />, children: stubbed(pageRoutes) }], { route })
  await screen.findByText('page body')
}

const trail = () => screen.queryByRole('navigation', { name: 'Breadcrumb' })

/** The trail as `[text, href or null]` per crumb. */
function crumbs() {
  const nav = trail()
  if (!nav) return null
  return within(nav)
    .getAllByRole('listitem')
    .map((li) => {
      const link = within(li).queryByRole('link')
      return link ? [link.textContent, link.getAttribute('href')] : [li.textContent, null]
    })
}

describe.each([
  ['/', 'the home page'],
  ['/accounts', 'a sidebar page'],
  ['/queue', 'a sidebar page'],
  ['/brand', 'a menu page'],
  ['/jobs', 'the jobs dashboard'],
  ['/jobs/list', 'a jobs tab'],
  ['/ai', 'the AI providers page'],
])('top level', (route, what) => {
  it(`shows no trail on ${what} (${route})`, async () => {
    await visit(route)
    expect(trail()).toBeNull()
  })
})

describe('static trails', () => {
  it('leads from Accounts to the connect page', async () => {
    await visit('/accounts/connect')
    expect(crumbs()).toEqual([
      ['Accounts', '/accounts'],
      ['Connect an account', null],
    ])
  })

  it('leads from Accounts to import and groups', async () => {
    await visit('/accounts/import')
    expect(crumbs()).toEqual([
      ['Accounts', '/accounts'],
      ['Import', null],
    ])
  })

  it('names the groups page', async () => {
    await visit('/accounts/groups')
    expect(crumbs()).toEqual([
      ['Accounts', '/accounts'],
      ['Groups', null],
    ])
  })

  it('names the page a sign-in returns to', async () => {
    await visit('/oauth-done')
    expect(crumbs()).toEqual([
      ['Accounts', '/accounts'],
      ['Connecting', null],
    ])
  })

  it('leads from AI providers to the add and history pages', async () => {
    await visit('/ai/new')
    expect(crumbs()).toEqual([
      ['AI providers', '/ai'],
      ['Add a provider', null],
    ])
  })

  it('leads from AI providers to its history', async () => {
    await visit('/ai/history')
    expect(crumbs()).toEqual([
      ['AI providers', '/ai'],
      ['History', null],
    ])
  })

  it('marks only the last crumb as the current page', async () => {
    await visit('/accounts/import')
    expect(document.querySelectorAll('nav[aria-label="Breadcrumb"] [aria-current="page"]')).toHaveLength(1)
  })
})
