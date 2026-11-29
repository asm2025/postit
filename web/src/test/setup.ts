import '@testing-library/jest-dom/vitest'
import { afterAll, afterEach, beforeAll, vi } from 'vitest'
import { cleanup } from '@testing-library/react'
import { COLLAPSED_KEY, PINNED_KEY, SIDEBAR_LAYOUT_KEY, resetCollapsedSections } from '@/components/shell/sidebarLayout'
import { initI18n, setLocale } from '@/i18n'
import { setActAs } from '@/workspace/store'
import { server } from './server'

// recharts' ResponsiveContainer observes its parent; jsdom has no ResizeObserver.
class ResizeObserverStub {
  observe = vi.fn()
  unobserve = vi.fn()
  disconnect = vi.fn()
}
vi.stubGlobal('ResizeObserver', ResizeObserverStub)

// Radix Select uses pointer capture and scrolls the chosen item into view; jsdom implements neither.
Element.prototype.hasPointerCapture = () => false
Element.prototype.releasePointerCapture = () => undefined
Element.prototype.scrollIntoView = () => undefined

beforeAll(async () => {
  await initI18n()
  await setLocale('en-US')
  server.listen({ onUnhandledRequest: 'error' })
})
afterEach(() => {
  cleanup()
  setActAs(null)
  localStorage.removeItem('postit.tzAsked')
  localStorage.removeItem(PINNED_KEY)
  localStorage.removeItem(SIDEBAR_LAYOUT_KEY)
  localStorage.removeItem(COLLAPSED_KEY)
  resetCollapsedSections()
  server.resetHandlers()
})
afterAll(() => {
  server.close()
})
