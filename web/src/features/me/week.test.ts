import { automaticWeek, dayIndex, WEEKDAYS, weekOf } from './week'

it('lists the weekdays Monday first, with Sunday as day 0', () => {
  expect(WEEKDAYS).toEqual(['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'])
  expect(WEEKDAYS.map(dayIndex)).toEqual([1, 2, 3, 4, 5, 6, 0])
})

describe('automaticWeek', () => {
  it('follows the region of the language', () => {
    expect(automaticWeek('en-US')).toEqual({ firstDay: 0, workDays: [1, 2, 3, 4, 5] })
    expect(automaticWeek('en-GB')).toEqual({ firstDay: 1, workDays: [1, 2, 3, 4, 5] })
    expect(automaticWeek('ar-EG')).toEqual({ firstDay: 6, workDays: [0, 1, 2, 3, 4] })
    expect(automaticWeek('not a tag')).toEqual({ firstDay: 0, workDays: [1, 2, 3, 4, 5] })
  })

  it('falls back when Intl.Locale has no week info', () => {
    withLocalePrototype({ getWeekInfo: undefined, weekInfo: undefined }, () => {
      expect(automaticWeek('en-GB')).toEqual({ firstDay: 0, workDays: [1, 2, 3, 4, 5] })
    })
  })

  it('reads the older weekInfo property when getWeekInfo is missing', () => {
    withLocalePrototype({ getWeekInfo: undefined, weekInfo: { firstDay: 6, weekend: [5, 6] } }, () => {
      expect(automaticWeek('en-US')).toEqual({ firstDay: 6, workDays: [0, 1, 2, 3, 4] })
    })
  })
})

describe('weekOf', () => {
  it('takes a saved first day and keeps the automatic work days', () => {
    expect(weekOf({ week_starts_on: 'saturday', work_days: null }, 'en-US')).toEqual({
      firstDay: 6,
      workDays: [1, 2, 3, 4, 5],
    })
  })

  it('takes saved work days in ascending day order', () => {
    expect(weekOf({ week_starts_on: null, work_days: ['monday', 'saturday', 'sunday'] }, 'en-US').workDays).toEqual([
      0, 1, 6,
    ])
  })

  it('follows the language for both when neither is saved', () => {
    expect(weekOf({ week_starts_on: null, work_days: null }, 'en-GB')).toEqual({
      firstDay: 1,
      workDays: [1, 2, 3, 4, 5],
    })
  })
})

/** Runs `run` with the given properties on Intl.Locale.prototype, then restores what was there. */
function withLocalePrototype(props: Record<string, unknown>, run: () => void) {
  const proto = Intl.Locale.prototype as unknown as Record<string, unknown>
  const saved = new Map<string, PropertyDescriptor | undefined>()
  for (const [key, value] of Object.entries(props)) {
    saved.set(key, Object.getOwnPropertyDescriptor(proto, key))
    Object.defineProperty(proto, key, { configurable: true, value })
  }
  try {
    run()
  } finally {
    for (const [key, descriptor] of saved) {
      if (descriptor) Object.defineProperty(proto, key, descriptor)
      else Reflect.deleteProperty(proto, key)
    }
  }
}
