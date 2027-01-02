import { screen, within } from '@testing-library/react'
import { API } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { LegalLinks } from './LegalLinks'

it('renders nothing when no legal page is configured', () => {
  const { container } = renderApp(<LegalLinks />, {
    status: 'signedOut',
    legal: { privacy: false, terms: false, data_deletion: false },
  })
  expect(container.querySelector('footer')).toBeNull()
  expect(screen.queryByRole('navigation', { name: 'Legal' })).toBeNull()
})

it('renders only enabled links in order inside the footer and legal nav', () => {
  renderApp(<LegalLinks className="custom" />, {
    status: 'signedOut',
    legal: { privacy: true, terms: true, data_deletion: true },
  })
  const nav = screen.getByRole('navigation', { name: 'Legal' })
  expect(nav.closest('footer')).toHaveClass('custom')
  const links = within(nav).getAllByRole('link')
  expect(links.map((link) => link.textContent)).toEqual(['Privacy policy', 'Terms of service', 'Data deletion'])
  expect(links.map((link) => link.getAttribute('href'))).toEqual([
    `${API}/legal/privacy`,
    `${API}/legal/terms`,
    `${API}/legal/data-deletion`,
  ])
  for (const link of links) {
    expect(link).toHaveAttribute('target', '_blank')
    expect(link).toHaveAttribute('rel', 'noopener noreferrer')
  }
})

it('renders only the enabled subset in order', () => {
  renderApp(<LegalLinks />, { status: 'signedOut', legal: { privacy: false, terms: true, data_deletion: true } })
  const links = within(screen.getByRole('navigation', { name: 'Legal' })).getAllByRole('link')
  expect(links.map((link) => link.textContent)).toEqual(['Terms of service', 'Data deletion'])
})

it('renders under dir="rtl"', () => {
  renderApp(
    <div dir="rtl">
      <LegalLinks />
    </div>,
    { status: 'signedOut', legal: { privacy: true, terms: false, data_deletion: true } },
  )
  const links = within(screen.getByRole('navigation', { name: 'Legal' })).getAllByRole('link')
  expect(links.map((link) => link.textContent)).toEqual(['Privacy policy', 'Data deletion'])
})

it('draws a rule above the links only when divided', () => {
  const legal = { privacy: true, terms: false, data_deletion: false }
  const { unmount } = renderApp(<LegalLinks />, { status: 'signedOut', legal })
  expect(screen.getByRole('navigation', { name: 'Legal' })).not.toHaveClass('border-t')
  unmount()
  renderApp(<LegalLinks divided />, { status: 'signedOut', legal })
  expect(screen.getByRole('navigation', { name: 'Legal' })).toHaveClass('border-t', 'border-line')
})
