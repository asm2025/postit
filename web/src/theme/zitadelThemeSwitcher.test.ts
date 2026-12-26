import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { screen, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { afterEach, beforeEach, describe, expect, it } from 'vitest'

const REPO_ROOT = join(__dirname, '..', '..', '..')
const SCRIPT = readFileSync(join(REPO_ROOT, 'docker', 'zitadel', 'login', 'theme-switcher.js'), 'utf8')
const CSS = readFileSync(join(REPO_ROOT, 'docker', 'zitadel', 'login', 'theme-switcher.css'), 'utf8')
const INFRA_CONF = readFileSync(join(REPO_ROOT, 'docker', 'shared', 'nginx', 'infra.conf'), 'utf8')

function clearModeCookie() {
  document.cookie = 'mode=; expires=Thu, 01 Jan 1970 00:00:00 GMT; path=/'
}

function getCookie(name: string): string {
  const prefix = `${name}=`
  for (const part of document.cookie.split(';')) {
    const trimmed = part.trim()
    if (trimmed.startsWith(prefix)) return trimmed.slice(prefix.length)
  }
  return ''
}

function stubSystemTheme(initialDark: boolean) {
  let dark = initialDark
  const listeners = new Set<() => void>()
  Object.defineProperty(window, 'matchMedia', {
    configurable: true,
    value: () => ({
      get matches() {
        return dark
      },
      addEventListener: (_: string, cb: () => void) => listeners.add(cb),
      removeEventListener: (_: string, cb: () => void) => listeners.delete(cb),
    }),
  })
  return {
    setDark(next: boolean) {
      dark = next
      listeners.forEach((cb) => {
        cb()
      })
    },
  }
}

/**
 * Simulates Zitadel's Go server rendering `/ui/login/` from the `mode` cookie, running
 * Zitadel's synchronous `theme.js`, and then executing our injected `theme-switcher.js`.
 */
function simulateZitadelPage() {
  const mode = getCookie('mode')
  const serverClass = mode === 'dark' || mode === 'auto-dark' ? 'lgn-dark-theme' : 'lgn-light-theme'
  document.documentElement.className = serverClass
  document.documentElement.setAttribute('data-theme-mode', '0')
  document.body.innerHTML = '<form id="login-form"><input name="loginName" /><button type="submit">Next</button></form>'

  // Mirror Zitadel v4.19.1 /ui/login/resources/scripts/theme.js
  if (document.documentElement.dataset.themeMode === '0') {
    const usesDark = mode === 'dark' || (mode !== 'light' && window.matchMedia('(prefers-color-scheme: dark)').matches)
    if (usesDark) {
      document.documentElement.classList.replace('lgn-light-theme', 'lgn-dark-theme')
      if (mode === '' || mode.startsWith('auto')) {
        document.cookie = 'mode=auto-dark; path=/'
      }
    } else {
      document.documentElement.classList.replace('lgn-dark-theme', 'lgn-light-theme')
      if (mode === '' || mode.startsWith('auto')) {
        document.cookie = 'mode=auto-light; path=/'
      }
    }
  }

  window.eval(SCRIPT)
}

describe('Zitadel login theme switcher', () => {
  beforeEach(() => {
    clearModeCookie()
    document.body.innerHTML = ''
    document.documentElement.className = ''
    document.documentElement.removeAttribute('data-theme-mode')
  })

  afterEach(() => {
    clearModeCookie()
    Reflect.deleteProperty(window, 'matchMedia')
  })

  it('mounts outside the form with CSP-safe buttons and no inline styles', () => {
    stubSystemTheme(false)
    simulateZitadelPage()

    const group = screen.getByRole('group', { name: 'Theme' })
    const form = document.getElementById('login-form')
    expect(form).not.toBeNull()
    expect(form?.contains(group)).toBe(false)
    expect(group.querySelector('[style]')).toBeNull()
    expect(group.hasAttribute('style')).toBe(false)

    const buttons = within(group).getAllByRole('button')
    expect(buttons.map((b) => b.getAttribute('aria-label'))).toEqual(['System theme', 'Light theme', 'Dark theme'])
    for (const button of buttons) {
      expect(button).toHaveAttribute('type', 'button')
    }
  })

  it('keeps light theme on the password step after switching from system mid-login', async () => {
    const user = userEvent.setup()
    stubSystemTheme(true)
    simulateZitadelPage()

    expect(document.documentElement).toHaveClass('lgn-dark-theme')
    expect(getCookie('mode')).toBe('auto-dark')
    expect(screen.getByRole('button', { name: 'System theme' })).toHaveAttribute('aria-pressed', 'true')

    await user.click(screen.getByRole('button', { name: 'Light theme' }))
    expect(document.documentElement).toHaveClass('lgn-light-theme')
    expect(document.documentElement).not.toHaveClass('lgn-dark-theme')
    expect(getCookie('mode')).toBe('light')
    expect(screen.getByRole('button', { name: 'Light theme' })).toHaveAttribute('aria-pressed', 'true')

    // Simulate clicking Next -> server renders the password step with Cookie: mode=light.
    simulateZitadelPage()
    expect(document.documentElement).toHaveClass('lgn-light-theme')
    expect(document.documentElement).not.toHaveClass('lgn-dark-theme')
    expect(getCookie('mode')).toBe('light')
    expect(screen.getByRole('button', { name: 'Light theme' })).toHaveAttribute('aria-pressed', 'true')
    expect(screen.getByRole('button', { name: 'System theme' })).toHaveAttribute('aria-pressed', 'false')
  })

  it('persists dark theme across the next step even when the OS is light', async () => {
    const user = userEvent.setup()
    stubSystemTheme(false)
    simulateZitadelPage()

    expect(document.documentElement).toHaveClass('lgn-light-theme')
    await user.click(screen.getByRole('button', { name: 'Dark theme' }))
    expect(document.documentElement).toHaveClass('lgn-dark-theme')
    expect(getCookie('mode')).toBe('dark')

    simulateZitadelPage()
    expect(document.documentElement).toHaveClass('lgn-dark-theme')
    expect(getCookie('mode')).toBe('dark')
    expect(screen.getByRole('button', { name: 'Dark theme' })).toHaveAttribute('aria-pressed', 'true')
  })

  it('switches back to system mode and tracks OS changes live', async () => {
    const user = userEvent.setup()
    const system = stubSystemTheme(true)
    document.cookie = 'mode=light; path=/'
    simulateZitadelPage()

    expect(document.documentElement).toHaveClass('lgn-light-theme')
    await user.click(screen.getByRole('button', { name: 'System theme' }))
    expect(document.documentElement).toHaveClass('lgn-dark-theme')
    expect(getCookie('mode')).toBe('auto-dark')

    system.setDark(false)
    expect(document.documentElement).toHaveClass('lgn-light-theme')
    expect(getCookie('mode')).toBe('auto-light')

    simulateZitadelPage()
    expect(document.documentElement).toHaveClass('lgn-light-theme')
    expect(screen.getByRole('button', { name: 'System theme' })).toHaveAttribute('aria-pressed', 'true')
  })

  it('mounts only one switcher when run twice', () => {
    stubSystemTheme(false)
    simulateZitadelPage()
    window.eval(SCRIPT)
    expect(document.querySelectorAll('.postit-theme-switcher')).toHaveLength(1)
  })

  it('is wired into nginx infra.conf and styled for light and dark themes', () => {
    expect(INFRA_CONF).toContain('href="/postit-login/theme-switcher.css"')
    expect(INFRA_CONF).toContain('src="/postit-login/theme-switcher.js"')
    expect(CSS).toContain('.postit-theme-switcher')
    expect(CSS).toContain('.lgn-dark-theme')
  })
})
