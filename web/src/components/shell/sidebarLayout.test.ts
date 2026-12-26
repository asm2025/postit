import { act, renderHook } from '@testing-library/react'
import { afterEach, vi } from 'vitest'
import {
  PINNED_KEY,
  SIDEBAR_LAYOUT_KEY,
  clampPercent,
  readSidebarWidth,
  safeStorage,
  useSidebarPinned,
  writeSidebarWidth,
} from './sidebarLayout'

afterEach(() => {
  vi.restoreAllMocks()
})

it('clamps the sidebar percentage', () => {
  expect(clampPercent(undefined)).toBe(20)
  expect(clampPercent(Number.NaN)).toBe(20)
  expect(clampPercent(5)).toBe(15)
  expect(clampPercent(95)).toBe(90)
  expect(clampPercent(33)).toBe(33)
})

it('defaults to pinned and remembers unpinning', () => {
  const { result, unmount } = renderHook(() => useSidebarPinned())
  expect(result.current[0]).toBe(true)
  act(() => {
    result.current[1](false)
  })
  expect(result.current[0]).toBe(false)
  expect(localStorage.getItem(PINNED_KEY)).toBe('false')
  unmount()
  expect(renderHook(() => useSidebarPinned()).result.current[0]).toBe(false)
})

it('stays pinned when storage throws', () => {
  vi.spyOn(Storage.prototype, 'getItem').mockImplementation(() => {
    throw new Error('blocked')
  })
  vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
    throw new Error('blocked')
  })
  const { result } = renderHook(() => useSidebarPinned())
  expect(result.current[0]).toBe(true)
  expect(() => {
    act(() => {
      result.current[1](false)
    })
  }).not.toThrow()
  expect(safeStorage.getItem('x')).toBeNull()
})

it('stays pinned when the localStorage property itself throws', () => {
  vi.spyOn(window, 'localStorage', 'get').mockImplementation(() => {
    throw new DOMException('blocked', 'SecurityError')
  })
  expect(safeStorage.getItem('x')).toBeNull()
  expect(() => {
    safeStorage.setItem('x', '1')
  }).not.toThrow()
  expect(renderHook(() => useSidebarPinned()).result.current[0]).toBe(true)
})

it('hides a corrupt saved layout from the library', () => {
  localStorage.setItem(SIDEBAR_LAYOUT_KEY, '{bad')
  expect(safeStorage.getItem(SIDEBAR_LAYOUT_KEY)).toBeNull()
  localStorage.setItem(SIDEBAR_LAYOUT_KEY, '{"sidebar":30,"content":70}')
  expect(safeStorage.getItem(SIDEBAR_LAYOUT_KEY)).toBe('{"sidebar":30,"content":70}')
})

it('hides a saved layout that is JSON but not a map of numbers', () => {
  for (const value of ['null', '5', '"x"', '[20,80]', '{}', '{"sidebar":"x"}']) {
    localStorage.setItem(SIDEBAR_LAYOUT_KEY, value)
    expect(safeStorage.getItem(SIDEBAR_LAYOUT_KEY)).toBeNull()
  }
})

it('reads the saved sidebar width with defaults, clamping, and corruption fallback', () => {
  expect(readSidebarWidth()).toBe(20)
  localStorage.setItem(SIDEBAR_LAYOUT_KEY, '{"sidebar":34,"content":66}')
  expect(readSidebarWidth()).toBe(34)
  localStorage.setItem(SIDEBAR_LAYOUT_KEY, '{"sidebar":5,"content":95}')
  expect(readSidebarWidth()).toBe(15)
  localStorage.setItem(SIDEBAR_LAYOUT_KEY, '{"sidebar":95,"content":5}')
  expect(readSidebarWidth()).toBe(90)
  localStorage.setItem(SIDEBAR_LAYOUT_KEY, '{bad')
  expect(readSidebarWidth()).toBe(20)
  vi.spyOn(Storage.prototype, 'getItem').mockImplementation(() => {
    throw new Error('blocked')
  })
  expect(readSidebarWidth()).toBe(20)
})

it('writes the clamped sidebar width summing to 100 and ignores blocked storage', () => {
  expect(writeSidebarWidth(42)).toBe(42)
  expect(JSON.parse(localStorage.getItem(SIDEBAR_LAYOUT_KEY) ?? '{}')).toEqual({ sidebar: 42, content: 58 })
  expect(writeSidebarWidth(99)).toBe(90)
  expect(JSON.parse(localStorage.getItem(SIDEBAR_LAYOUT_KEY) ?? '{}')).toEqual({ sidebar: 90, content: 10 })
  expect(writeSidebarWidth(2)).toBe(15)
  expect(JSON.parse(localStorage.getItem(SIDEBAR_LAYOUT_KEY) ?? '{}')).toEqual({ sidebar: 15, content: 85 })
  vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
    throw new Error('blocked')
  })
  expect(() => writeSidebarWidth(30)).not.toThrow()
})
