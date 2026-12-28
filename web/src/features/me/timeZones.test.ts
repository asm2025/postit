import { afterEach, vi } from 'vitest'
import { effectiveZone } from './timeZones'

afterEach(() => {
  vi.restoreAllMocks()
})

it('uses the saved zone, else the browser zone, else UTC', () => {
  expect(effectiveZone(null, 'Asia/Tokyo')).toBe('Asia/Tokyo')
  expect(effectiveZone('UTC', 'Asia/Tokyo')).toBe('UTC')
  expect(effectiveZone('Europe/Paris', 'Asia/Tokyo')).toBe('Europe/Paris')
  expect(effectiveZone(null, null)).toBe('UTC')
  expect(effectiveZone(null, '')).toBe('UTC')
})

it('detects the browser zone when none is passed', () => {
  vi.spyOn(Intl.DateTimeFormat.prototype, 'resolvedOptions').mockReturnValue({
    timeZone: 'Asia/Tokyo',
  } as Intl.ResolvedDateTimeFormatOptions)
  expect(effectiveZone(null)).toBe('Asia/Tokyo')
  expect(effectiveZone('UTC')).toBe('UTC')
})
