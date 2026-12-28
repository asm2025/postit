import { afterEach, vi } from 'vitest'
import { browserZone, effectiveZone } from './timeZones'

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

it('treats a browser zone that cannot format times as unknown', () => {
  // What Chromium reports when it does not recognize the system's zone.
  vi.spyOn(Intl.DateTimeFormat.prototype, 'resolvedOptions').mockReturnValue({
    timeZone: 'Etc/Unknown',
  } as Intl.ResolvedDateTimeFormatOptions)
  expect(browserZone()).toBeNull()
  expect(effectiveZone(null)).toBe('UTC')
})
