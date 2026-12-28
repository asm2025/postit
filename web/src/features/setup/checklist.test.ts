import { preferencesFixture } from '@/test/fixtures'
import type { BrandProfile } from '@/features/brand/queries'
import { checklistItems } from './checklist'

const emptyBrand: BrandProfile = {
  audience: '',
  avoid_words: [],
  description: '',
  examples: [],
  offerings: '',
  id: null,
  default_language: null,
}
const brand: BrandProfile = { ...emptyBrand, id: '018f0000-0000-7000-8000-0000000000b1' }
const prefs = preferencesFixture({ setup_completed_at: null, timezone: null })

const byId = (items: ReturnType<typeof checklistItems>) => Object.fromEntries(items.map((i) => [i.id, i.done]))

it('checklist derives each item from data', () => {
  const none = checklistItems({ prefs, brand: emptyBrand, accounts: 0, providers: 0 })
  expect(none.map((i) => i.id)).toEqual(['language', 'brand', 'account', 'ai'])
  expect(byId(none)).toEqual({ language: false, brand: false, account: false, ai: false })
  expect(byId(checklistItems({ prefs, brand, accounts: 0, providers: 0 }))).toMatchObject({
    brand: true,
    account: false,
  })
  expect(byId(checklistItems({ prefs, brand: emptyBrand, accounts: 2, providers: 0 }))).toMatchObject({
    brand: false,
    account: true,
  })
  expect(byId(checklistItems({ prefs, brand: emptyBrand, accounts: 0, providers: 1 }))).toMatchObject({ ai: true })
  for (const item of none) expect(item.to).toMatch(/^\//)
})

it('the language item ticks once a zone is saved or setup is finished', () => {
  const lang = (p: Parameters<typeof preferencesFixture>[0]) =>
    byId(
      checklistItems({
        prefs: preferencesFixture({ setup_completed_at: null, ...p }),
        brand: emptyBrand,
        accounts: 0,
        providers: 0,
      }),
    ).language
  expect(lang({ timezone: null })).toBe(false)
  expect(lang({ timezone: 'UTC' })).toBe(true)
  expect(lang({ timezone: 'Europe/Paris' })).toBe(true)
  expect(lang({ timezone: null, setup_completed_at: '2026-12-01T10:00:00Z' })).toBe(true)
})

it('no AI on the server drops the AI item', () => {
  const items = checklistItems({ prefs, brand, accounts: 1, providers: null })
  expect(items.map((i) => i.id)).toEqual(['language', 'brand', 'account'])
})
