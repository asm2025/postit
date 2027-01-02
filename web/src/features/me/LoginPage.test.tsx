import { screen, within } from '@testing-library/react'
import { localeUnsaved, setLocale, setLocaleUnsaved } from '@/i18n'
import { renderApp } from '@/test/render'
import { LoginPage } from './LoginPage'

afterEach(async () => {
  setLocaleUnsaved(false)
  await setLocale('en-US')
})

it('shows why the user is signed out', () => {
  renderApp(<LoginPage />, { status: 'signedOut', session: { notice: 'Sign-in was canceled or denied.' } })
  expect(screen.getByRole('alert')).toHaveTextContent('Sign-in was canceled or denied.')
  expect(screen.getByRole('button', { name: 'Sign in' })).toBeEnabled()
})

it('shows no language switch while one language ships', () => {
  renderApp(<LoginPage />, { status: 'signedOut' })
  expect(screen.queryByRole('combobox', { name: 'Language' })).not.toBeInTheDocument()
  expect(localeUnsaved()).toBe(false)
})

it('renders enabled legal links on the sign-in page', () => {
  renderApp(<LoginPage />, {
    status: 'signedOut',
    legal: { privacy: true, terms: true, data_deletion: false },
  })
  const nav = screen.getByRole('navigation', { name: 'Legal' })
  expect(nav.closest('footer')).not.toBeNull()
  expect(
    within(nav)
      .getAllByRole('link')
      .map((link) => link.textContent),
  ).toEqual(['Privacy policy', 'Terms of service'])
})

it('omits the legal footer when no pages are configured', () => {
  renderApp(<LoginPage />, { status: 'signedOut' })
  expect(screen.queryByRole('navigation', { name: 'Legal' })).not.toBeInTheDocument()
})
