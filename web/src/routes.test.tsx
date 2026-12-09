import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import type { RouteObject } from 'react-router'
import { pageRoutes, TOP_LEVEL_PATHS } from './routes'

interface Page {
  path: string
  hasTrail: boolean
}

/** Every page under the shell with its full path, joined through the pathless guard layouts. */
function pages(routes: RouteObject[], parent = ''): Page[] {
  return routes.flatMap((route) => {
    const own = route.path ? `${parent}/${route.path}`.replace(/\/+/g, '/') : parent
    const handle = route.handle as { trail?: unknown; Trail?: unknown } | undefined
    const hasTrail = handle?.trail !== undefined || handle?.Trail !== undefined
    if (route.children) return pages(route.children, own).map((p) => ({ ...p, hasTrail: p.hasTrail || hasTrail }))
    // An index route has no path of its own: it is its parent's.
    return [{ path: own === '' ? '/' : own, hasTrail }]
  })
}

const SRC = __dirname
const read = (...parts: string[]) => readFileSync(join(SRC, ...parts), 'utf8')

/** The paths a navigation file links to: `to="/x"` in JSX and `to: '/x'` in a list. */
function linksIn(source: string): string[] {
  return [...source.matchAll(/\bto(?:=|: )["'](\/[^"']*)["']/g)].map((m) => m[1])
}

it('every page is top level or carries a breadcrumb trail', () => {
  const missing = pages(pageRoutes)
    .filter((p) => !TOP_LEVEL_PATHS.includes(p.path) && !p.hasTrail)
    .map((p) => p.path)
  expect(missing).toEqual([])
})

it('no top-level page carries a trail', () => {
  const extra = pages(pageRoutes)
    .filter((p) => TOP_LEVEL_PATHS.includes(p.path) && p.hasTrail)
    .map((p) => p.path)
  expect(extra).toEqual([])
})

it('every top-level path is a page', () => {
  const paths = pages(pageRoutes).map((p) => p.path)
  expect(TOP_LEVEL_PATHS.filter((p) => !paths.includes(p))).toEqual([])
})

it('the sidebar, the account menu, and the jobs tabs lead only to top-level pages, and all of them', () => {
  const linked = [
    ...linksIn(read('components', 'Shell.tsx')),
    ...linksIn(read('components', 'shell', 'UserMenu.tsx')),
    ...linksIn(read('features', 'jobs', 'JobsNav.tsx')),
    ...linksIn(read('features', 'contacts', 'ContactsNav.tsx')),
  ]
  expect(linked.length).toBeGreaterThan(15)
  expect(linked.filter((p) => !TOP_LEVEL_PATHS.includes(p))).toEqual([])
  expect(TOP_LEVEL_PATHS.filter((p) => !linked.includes(p))).toEqual([])
})
