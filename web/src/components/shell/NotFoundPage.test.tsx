import { render, screen } from '@testing-library/react'
import { createMemoryRouter, RouterProvider } from 'react-router'
import { expect, it } from 'vitest'
import { NotFoundPage } from './NotFoundPage'

it('an address that names no page says so and leads home', async () => {
  const router = createMemoryRouter([{ path: '*', element: <NotFoundPage /> }], { initialEntries: ['/admin/users'] })
  render(<RouterProvider router={router} />)
  expect(await screen.findByRole('heading', { name: 'There is no page here' })).toBeInTheDocument()
  expect(screen.getByRole('link', { name: 'Go to Home' })).toHaveAttribute('href', '/')
})
