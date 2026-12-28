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

const NAMED_COLORS = new Set(
  `aliceblue antiquewhite aqua aquamarine azure beige bisque black blanchedalmond blue blueviolet brown
  burlywood cadetblue chartreuse chocolate coral cornflowerblue cornsilk crimson cyan darkblue darkcyan
  darkgoldenrod darkgray darkgreen darkgrey darkkhaki darkmagenta darkolivegreen darkorange darkorchid darkred
  darksalmon darkseagreen darkslateblue darkslategray darkslategrey darkturquoise darkviolet deeppink
  deepskyblue dimgray dimgrey dodgerblue firebrick floralwhite forestgreen fuchsia gainsboro ghostwhite gold
  goldenrod gray green greenyellow grey honeydew hotpink indianred indigo ivory khaki lavender lavenderblush
  lawngreen lemonchiffon lightblue lightcoral lightcyan lightgoldenrodyellow lightgray lightgreen lightgrey
  lightpink lightsalmon lightseagreen lightskyblue lightslategray lightslategrey lightsteelblue lightyellow lime
  limegreen linen magenta maroon mediumaquamarine mediumblue mediumorchid mediumpurple mediumseagreen
  mediumslateblue mediumspringgreen mediumturquoise mediumvioletred midnightblue mintcream mistyrose moccasin
  navajowhite navy oldlace olive olivedrab orange orangered orchid palegoldenrod palegreen paleturquoise
  palevioletred papayawhip peachpuff peru pink plum powderblue purple rebeccapurple red rosybrown royalblue
  saddlebrown salmon sandybrown seagreen seashell sienna silver skyblue slateblue slategray slategrey snow
  springgreen steelblue tan teal thistle tomato turquoise violet wheat white whitesmoke yellow yellowgreen
  transparent currentcolor canvas canvastext linktext visitedtext activetext buttonface buttontext field
  fieldtext highlight highlighttext selecteditem selecteditemtext mark marktext graytext accentcolor
  accentcolortext`
    .split(/\s+/)
    .filter(Boolean),
)

const COLOR_FUNCTIONS = /\b(?:rgb|rgba|hsl|hsla|hwb|lab|lch|oklab|oklch|color|color-mix|device-cmyk|light-dark)\(/i
const HEX_COLOR = /#[0-9a-f]{3,8}\b/i

function withoutComments(css: string): string {
  return css.replace(/\/\*[\s\S]*?\*\//g, '')
}

const declarations = [...withoutComments(calendar).matchAll(/([\w-]+)\s*:\s*([^;{}]+?)\s*(?:;|(?=\}))/g)].map(
  (match) => ({
    property: match[1],
    value: match[2].trim(),
  }),
)

function ruleBody(selector: string): string {
  const match = new RegExp(`${selector.replaceAll('.', '\\.')}\\s*\\{([^}]*)\\}`).exec(calendar)
  expect(match, selector).not.toBeNull()
  return match?.[1] ?? ''
}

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

  it('uses no color literal in any declaration', () => {
    expect(declarations.length).toBeGreaterThan(0)
    expect(withoutComments(calendar)).not.toMatch(HEX_COLOR)
    expect(withoutComments(calendar)).not.toMatch(COLOR_FUNCTIONS)
    for (const { property, value } of declarations) {
      expect(value, `${property} hex`).not.toMatch(HEX_COLOR)
      expect(value, `${property} function`).not.toMatch(COLOR_FUNCTIONS)
      const withoutVars = value.replace(/var\(--[a-z0-9-]+\)/gi, ' ')
      for (const word of withoutVars.match(/[a-z]+/gi) ?? []) {
        expect(NAMED_COLORS.has(word.toLowerCase()), `${property}: ${value}`).toBe(false)
      }
    }
  })

  it('selects no generated Breezy class', () => {
    expect(calendar).not.toMatch(/\.fc-breezy-/)
  })

  it('gives the more link and popover close button a 44 px minimum height', () => {
    for (const selector of ['.postit-calendar-more', '.postit-calendar-more-inner', '.postit-calendar-close']) {
      expect(ruleBody(selector), selector).toMatch(/min-height:\s*2\.75rem/)
    }
  })
})
