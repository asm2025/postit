import { act, renderHook } from '@testing-library/react'
import { afterEach, vi } from 'vitest'
import { PINNED_KEY, SIDEBAR_LAYOUT_KEY, clampPercent, safeStorage, useSidebarPinned } from './sidebarLayout'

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
