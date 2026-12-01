import { formatBytes, greeting, initials, relativeTime } from './format'

describe('relativeTime', () => {
  const now = new Date('2026-10-05T12:00:00Z')
  it('formats minutes, hours and days', () => {
    expect(relativeTime('2026-10-05T11:55:00Z', 'en-US', now)).toBe('5 minutes ago')
    expect(relativeTime('2026-10-05T09:00:00Z', 'en-US', now)).toBe('3 hours ago')
    expect(relativeTime('2026-10-03T12:00:00Z', 'en-US', now)).toBe('2 days ago')
    expect(relativeTime('2026-10-05T11:59:50Z', 'en-US', now)).toBe('just now')
  })
})

describe('initials', () => {
  it('uses first and last word, falls back for blanks', () => {
    expect(initials('Postit Admin')).toBe('PA')
    expect(initials('  ada   king lovelace ')).toBe('AL')
    expect(initials('root')).toBe('RO')
    expect(initials('   ')).toBe('?')
  })
})

describe('greeting', () => {
  it('follows the time of day', () => {
    expect(greeting('en-US', new Date(2026, 9, 5, 3))).toBe('Working late')
    expect(greeting('en-US', new Date(2026, 9, 5, 9))).toBe('Good morning')
    expect(greeting('en-US', new Date(2026, 9, 5, 14))).toBe('Good afternoon')
    expect(greeting('en-US', new Date(2026, 9, 5, 21))).toBe('Good evening')
  })
})

describe('formatBytes', () => {
  it('picks the largest unit that keeps the number above one', () => {
    expect(formatBytes(0, 'en-US')).toBe('0 bytes')
    expect(formatBytes(1, 'en-US')).toBe('1 byte')
    expect(formatBytes(2, 'en-US')).toBe('2 bytes')
    expect(formatBytes(1023, 'en-US')).toBe('1,023 bytes')
    expect(formatBytes(1536, 'en-US')).toBe('1.5 kB')
    expect(formatBytes(5 * 1024 * 1024, 'en-US')).toBe('5 MB')
    expect(formatBytes(3 * 1024 ** 3, 'en-US')).toBe('3 GB')
  })

  it('moves up a unit when rounding reaches the next one', () => {
    expect(formatBytes(1023.6, 'en-US')).toBe('1 kB')
    expect(formatBytes(1024 * 1024 - 20, 'en-US')).toBe('1 MB')
  })
})
