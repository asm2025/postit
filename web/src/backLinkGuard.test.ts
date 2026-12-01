import { readdirSync, readFileSync } from 'node:fs'
import { join, relative, sep } from 'node:path'

// Navigation to a parent page is the breadcrumb trail's job (`components/shell/TrailBar.tsx`). A page that
// renders a "Back to ..." link has drifted from it. The controls kept on purpose are buttons (the workspace
// banner's, random mode's), not links, and are not what this looks for.
const SRC = __dirname

function files(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((e) => {
    const path = join(dir, e.name)
    if (e.isDirectory()) return files(path)
    return e.name.endsWith('.tsx') && !e.name.endsWith('.test.tsx') ? [path] : []
  })
}

// A `<Link ...>` whose children name a key ending in `.back` or `:back`.
const BACK_LINK = /<Link\b[^>]*>\s*\{t\(\s*['"`][^'"`]*[.:]back['"`]/

it('no page renders a Back link', () => {
  const found = files(SRC)
    .filter((path) => BACK_LINK.test(readFileSync(path, 'utf8')))
    .map((path) => relative(SRC, path).split(sep).join('/'))
  expect(found).toEqual([])
})

it('the pattern finds a back link when there is one', () => {
  expect(BACK_LINK.test(`<Link to="/accounts">{t('accounts:back')}</Link>`)).toBe(true)
  expect(BACK_LINK.test(`<Link to="/ai">{t('ai:add.back')}</Link>`)).toBe(true)
  expect(BACK_LINK.test(`<Button onClick={go}>{t('compose:mode.backToEditor')}</Button>`)).toBe(false)
})
