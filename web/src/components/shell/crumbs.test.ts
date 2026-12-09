import type { UIMatch } from 'react-router'
import { SECTIONS, trailOf } from './crumbs'

const match = (handle: unknown, params: Record<string, string> = {}): UIMatch =>
  ({ id: 'x', pathname: '/x', params, data: undefined, loaderData: undefined, handle }) as UIMatch

it('is null on a page with no trail', () => {
  expect(trailOf([match(undefined), match({})])).toBeNull()
})

it('takes the deepest match that has a trail', () => {
  const outer = [{ label: 'shell.accounts' as const }]
  const inner = [{ label: 'shell.queue' as const }]
  expect(trailOf([match({ trail: outer }), match({ trail: inner }), match(undefined)])).toEqual({
    kind: 'static',
    items: inner,
  })
})

it('hands a data trail the params of its own match', () => {
  const Trail = () => null
  expect(trailOf([match(undefined, { id: 'layout' }), match({ Trail }, { id: 'a1' })])).toEqual({
    kind: 'data',
    Trail,
    params: { id: 'a1' },
  })
})

it('leads every section to a path of its own', () => {
  expect(Object.values(SECTIONS).map((s) => s.to)).toEqual([
    '/accounts',
    '/compose',
    '/queue',
    '/history',
    '/ai',
    '/jobs',
    '/contacts',
  ])
})
