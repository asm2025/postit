/// <reference types="node" />
import { readFileSync } from 'node:fs'
import path from 'node:path'

const dir = import.meta.dirname
const theme = readFileSync(
  path.resolve(dir, '../../../node_modules/@fullcalendar/react/themes/breezy/theme.css'),
  'utf8',
)
const calendar = readFileSync(path.resolve(dir, 'calendar.css'), 'utf8')

const themeNames = [...theme.matchAll(/--fc-breezy-[a-z0-9-]+/g)].map((match) => match[0])
const required = [
  ...new Set([
    ...themeNames.filter((name) => name !== '--fc-breezy-border-style'),
    '--fc-breezy-event',
    '--fc-breezy-event-contrast',
    '--fc-breezy-background-event',
  ]),
]

describe('calendar theme', () => {
  const originalTz = process.env.TZ
  beforeAll(() => {
    process.env.TZ = 'America/Los_Angeles'
  })
  afterAll(() => {
    process.env.TZ = originalTz
  })

  it('defines every Breezy color variable from a postit token', () => {
    for (const name of required) {
      const match = new RegExp(`${name}\\s*:\\s*([^;]+);`).exec(calendar)
      expect(match, name).not.toBeNull()
      expect(match?.[1].trim(), name).toMatch(/^var\(--[a-z0-9-]+\)$/)
    }
  })

  it('uses no color literal', () => {
    expect(calendar).not.toMatch(/#[0-9a-fA-F]{3,8}\b/)
    expect(calendar).not.toMatch(/\b(?:rgba?|hsla?|hwb|lab|lch|oklab|oklch|color)\(/)
    expect(calendar).not.toMatch(/\b(?:white|black|red|green|blue|gray|grey|transparent)\b/i)
    expect(calendar).not.toMatch(/\bcurrentcolor\b/i)
  })

  it('selects no generated Breezy class', () => {
    expect(calendar).not.toMatch(/\.fc-breezy-/)
  })
})
