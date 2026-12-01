import { render, screen, within } from '@testing-library/react'
import { MemoryRouter } from 'react-router'
import { Breadcrumbs } from './Breadcrumbs'

function show(items: Parameters<typeof Breadcrumbs>[0]['items']) {
  return render(
    <MemoryRouter>
      <Breadcrumbs label="Breadcrumbs" items={items} />
    </MemoryRouter>,
  )
}

it('renders the items in order inside a labeled navigation', () => {
  show([{ label: 'Accounts', to: '/accounts' }, { label: 'Import' }])
  const nav = screen.getByRole('navigation', { name: 'Breadcrumbs' })
  expect(
    within(nav)
      .getAllByRole('listitem')
      .map((li) => li.textContent),
  ).toEqual(['Accounts', 'Import'])
})

it('links every item but the last, which is the current page', () => {
  show([{ label: 'Accounts', to: '/accounts' }, { label: 'Connect', to: '/accounts/connect' }, { label: 'Mastodon' }])
  const links = screen.getAllByRole('link')
  expect(links.map((l) => [l.textContent, l.getAttribute('href')])).toEqual([
    ['Accounts', '/accounts'],
    ['Connect', '/accounts/connect'],
  ])
  const current = screen.getByText('Mastodon')
  expect(current).toHaveAttribute('aria-current', 'page')
  expect(current.closest('a')).toBeNull()
  expect(document.querySelectorAll('[aria-current="page"]')).toHaveLength(1)
})

it('hides the separators from assistive technology', () => {
  show([{ label: 'Accounts', to: '/accounts' }, { label: 'Import' }])
  const separators = document.querySelectorAll('[data-slot="breadcrumb-separator"]')
  expect(separators).toHaveLength(1)
  expect(separators[0]).toHaveAttribute('aria-hidden', 'true')
  // The separator is a list item in markup, but the names the list exposes stay the two crumbs.
  expect(screen.getAllByRole('listitem')).toHaveLength(2)
})

it('keeps the full text of a long last label in its title', () => {
  const long = 'A very long account name that does not fit in one line of the trail at all'
  show([{ label: 'Accounts', to: '/accounts' }, { label: long }])
  const current = screen.getByText(long)
  expect(current).toHaveAttribute('title', long)
  expect(current).toHaveClass('truncate')
})

it('renders a node label as given, for user text wrapped by the caller', () => {
  show([{ label: 'Accounts', to: '/accounts' }, { label: <bdi dir="auto">Ünïcode</bdi> }])
  expect(screen.getByText('Ünïcode').tagName).toBe('BDI')
})

it('takes the title of a node label from the caller', () => {
  show([
    { label: 'Accounts', to: '/accounts' },
    { label: <bdi dir="auto">Ünïcode</bdi>, title: 'Ünïcode' },
  ])
  expect(screen.getByText('Ünïcode').parentElement).toHaveAttribute('title', 'Ünïcode')
})

it('keeps a last item that names a place as a link, for a parent that stands in for a missing page', () => {
  show([{ label: 'Accounts', to: '/accounts' }])
  expect(screen.getByRole('link', { name: 'Accounts' })).toHaveAttribute('href', '/accounts')
  expect(document.querySelector('[aria-current="page"]')).toBeNull()
})
