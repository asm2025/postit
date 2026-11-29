import { act, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import type { ReactElement } from 'react'
import { Route, Routes } from 'react-router'
import { COLLAPSED_KEY, PINNED_KEY, SIDEBAR_LAYOUT_KEY, resetCollapsedSections } from '@/components/shell/sidebarLayout'
import { server } from '@/test/server'
import { API, delegatedWorkspaceFixture, meFixture, ownWorkspaceFixture } from '@/test/fixtures'
import { renderApp } from '@/test/render'
import { Shell } from './Shell'

function app(page: ReactElement = <div>page body</div>) {
  return (
    <Routes>
      <Route element={<Shell />}>
        <Route index element={page} />
      </Route>
    </Routes>
  )
}

function mock(role: 'admin' | 'member') {
  server.use(
    http.get(`${API}/api/v1/me`, () => HttpResponse.json(meFixture({ role }))),
    http.get(`${API}/api/v1/users`, () => HttpResponse.json({ data: [], page: 1, page_size: 1, total: 3 })),
    http.get(`${API}/api/v1/admin/jobs/stats`, () =>
      HttpResponse.json({
        states: [
          { key: 'failed', count: 4 },
          { key: 'dead', count: 1 },
          { key: 'queued', count: 9 },
        ],
        queues: [],
        types: [],
        throughput: [],
        window_hours: 24,
      }),
    ),
  )
}

it('shows admin navigation and the pending badge to admins', async () => {
  mock('admin')
  renderApp(null, { routes: app() })
  expect(await screen.findByRole('link', { name: /users/i })).toBeInTheDocument()
  expect(await screen.findByText('3')).toBeInTheDocument()
  expect(screen.getByRole('link', { name: /audit/i })).toBeInTheDocument()
  const jobs = screen.getByRole('link', { name: /jobs/i })
  expect(jobs).toHaveAttribute('href', '/jobs')
  // The count is announced with its meaning, not as a bare number.
  expect(await screen.findByRole('link', { name: /jobs\s*5\s*failed jobs/i })).toBeInTheDocument()
})

it('lists the publishing pages in reading order, with settings below', async () => {
  mock('member')
  renderApp(null, { routes: app() })
  const nav = await screen.findByRole('navigation', { name: 'Main' })
  await screen.findByText('page body')

  expect(
    within(nav)
      .getAllByRole('link')
      .map((l) => l.textContent),
  ).toEqual([
    'Home',
    'Compose',
    'Queue',
    'History',
    'Media',
    'Campaigns',
    'Accounts',
    'Profile and preferences',
    'Brand profile',
    'Delegations',
  ])
})

it('hides admin navigation from members', async () => {
  mock('member')
  renderApp(null, { routes: app() })
  expect(await screen.findByText('page body')).toBeInTheDocument()
  expect(screen.queryByRole('link', { name: /users/i })).not.toBeInTheDocument()
  expect(screen.queryByRole('link', { name: /jobs/i })).not.toBeInTheDocument()
})

const OLIVE = '0000000a-0000-7000-8000-00000000000a'
const LIMITED = '0000000b-0000-7000-8000-00000000000b'
const workspaces = [
  ownWorkspaceFixture(),
  delegatedWorkspaceFixture(OLIVE, { level: 'edit' }),
  delegatedWorkspaceFixture(LIMITED, {
    level: 'publish',
    all_accounts: false,
    account_ids: ['a1', 'a2'],
    owner: { id: LIMITED, display_name: 'Lena Limited', status: 'active' },
  }),
]

it('switcher lists own and received workspaces', async () => {
  mock('member')
  renderApp(null, { routes: app(), workspaces })
  await userEvent.click(await screen.findByRole('combobox', { name: 'Workspace' }))
  const list = await screen.findByRole('listbox')
  expect(within(list).getByRole('option', { name: 'My workspace' })).toBeInTheDocument()
  expect(within(list).getByRole('option', { name: "Olive Owner's workspace · Can edit" })).toBeInTheDocument()
  expect(
    within(list).getByRole('option', { name: "Lena Limited's workspace · Can publish · 2 accounts" }),
  ).toBeInTheDocument()
})

it('switcher shows only whose workspace it is, with the full label as tooltip', async () => {
  mock('member')
  renderApp(null, { routes: app(), actAs: LIMITED, workspaces })
  const trigger = await screen.findByRole('combobox', { name: 'Workspace' })
  const full = "Lena Limited's workspace · Can publish · 2 accounts"
  expect(trigger).toHaveAttribute('title', full)
  expect(trigger).toHaveTextContent(/^Lena Limited's workspace$/)
  // Fills the sidebar column and ends in an ellipsis instead of growing past it.
  expect(trigger).toHaveClass('w-full', 'min-w-0', '*:data-[slot=select-value]:truncate')
  expect(trigger).not.toHaveClass('w-fit')

  await userEvent.click(trigger)
  const option = within(await screen.findByRole('listbox')).getByRole('option', { name: full })
  expect(option).toHaveClass('whitespace-normal', 'break-words')
})

it('has no switcher when the user has only their own workspace', async () => {
  mock('member')
  renderApp(null, { routes: app() })
  expect(await screen.findByText('page body')).toBeInTheDocument()
  expect(screen.queryByRole('combobox', { name: 'Workspace' })).not.toBeInTheDocument()
})

it('banner shows while delegated and its button returns to own', async () => {
  mock('member')
  renderApp(null, { routes: app(), actAs: OLIVE, workspaces })
  const banner = (await screen.findByText(/You are working in/)).closest<HTMLElement>('[role="status"]')
  if (!banner) throw new Error('no banner')
  expect(banner).toHaveTextContent("You are working in Olive Owner's workspace (Can edit)")

  await userEvent.click(within(banner).getByRole('button', { name: 'Back to my workspace' }))

  await waitFor(() => {
    expect(screen.queryByText(/You are working in/)).not.toBeInTheDocument()
  })
})

it('shows no banner in the own workspace', async () => {
  mock('member')
  renderApp(null, { routes: app(), workspaces })
  expect(await screen.findByText('page body')).toBeInTheDocument()
  expect(screen.queryByText(/You are working in/)).not.toBeInTheDocument()
})

it('Delegations shows in every workspace', async () => {
  mock('member')
  renderApp(null, { routes: app(), workspaces })
  expect(await screen.findByRole('link', { name: 'Delegations' })).toHaveAttribute('href', '/delegations')
})

it('Delegations shows while delegated too', async () => {
  mock('member')
  renderApp(null, { routes: app(), actAs: OLIVE, workspaces })
  expect(await screen.findByRole('link', { name: 'Delegations' })).toBeInTheDocument()
})

it('admin section only for admins', async () => {
  mock('admin')
  renderApp(null, { routes: app() })
  expect(await screen.findByRole('link', { name: 'Platforms' })).toHaveAttribute('href', '/admin/platforms')
  expect(screen.getByRole('link', { name: 'Publishing' })).toHaveAttribute('href', '/admin/publishing')
})

describe('sidebar sections', () => {
  it('folds a section and remembers it', async () => {
    mock('member')
    const user = userEvent.setup()
    const { unmount } = renderApp(null, { routes: app() })
    const settings = await screen.findByRole('button', { name: 'Settings' })
    expect(settings).toHaveAttribute('aria-expanded', 'true')
    expect(screen.getByRole('link', { name: 'Brand profile' })).toBeInTheDocument()
    await user.click(settings)
    expect(settings).toHaveAttribute('aria-expanded', 'false')
    expect(screen.queryByRole('link', { name: 'Brand profile' })).toBeNull()
    // The main links have no section and stay.
    expect(screen.getByRole('link', { name: 'Compose' })).toBeInTheDocument()
    expect(JSON.parse(localStorage.getItem(COLLAPSED_KEY) ?? '[]')).toEqual(['settings'])
    unmount()
    // A reload: the next read comes from storage.
    resetCollapsedSections()
    renderApp(null, { routes: app() })
    expect(await screen.findByRole('button', { name: 'Settings' })).toHaveAttribute('aria-expanded', 'false')
    await user.click(screen.getByRole('button', { name: 'Settings' }))
    expect(screen.getByRole('link', { name: 'Brand profile' })).toBeInTheDocument()
    expect(JSON.parse(localStorage.getItem(COLLAPSED_KEY) ?? '[]')).toEqual([])
  })

  it('follows a section folded in another tab', async () => {
    mock('member')
    renderApp(null, { routes: app() })
    const settings = await screen.findByRole('button', { name: 'Settings' })
    act(() => {
      localStorage.setItem(COLLAPSED_KEY, '["settings"]')
      window.dispatchEvent(new StorageEvent('storage', { key: COLLAPSED_KEY }))
    })
    expect(settings).toHaveAttribute('aria-expanded', 'false')
  })

  it('ignores a saved value that is not a list of sections', async () => {
    localStorage.setItem(COLLAPSED_KEY, '{"settings":true}')
    mock('member')
    renderApp(null, { routes: app() })
    expect(await screen.findByRole('button', { name: 'Settings' })).toHaveAttribute('aria-expanded', 'true')
  })

  it('folding a section in the overlay keeps the overlay open', async () => {
    localStorage.setItem(PINNED_KEY, 'false')
    mock('member')
    const user = userEvent.setup()
    renderApp(null, { routes: app() })
    await user.click(await screen.findByRole('button', { name: 'Open menu' }))
    const dialog = await screen.findByRole('dialog')
    await user.click(within(dialog).getByRole('button', { name: 'Settings' }))
    expect(within(dialog).getByRole('button', { name: 'Settings' })).toHaveAttribute('aria-expanded', 'false')
    expect(screen.getByRole('dialog')).toBeInTheDocument()
  })

  it('a folded admin section says when something inside needs attention', async () => {
    mock('admin')
    const user = userEvent.setup()
    renderApp(null, { routes: app() })
    // The counts have loaded once the Users link shows its pending count.
    await screen.findByText('3')
    await user.click(screen.getByRole('button', { name: 'Admin' }))
    // Like the failed jobs count, the words are announced after the title.
    expect(await screen.findByRole('button', { name: /^admin\s*needs attention$/i })).toHaveAttribute(
      'aria-expanded',
      'false',
    )
  })

  it('a folded section stands out when it holds the current page', async () => {
    localStorage.setItem(COLLAPSED_KEY, '["settings"]')
    mock('member')
    renderApp(null, {
      route: '/brand',
      routes: (
        <Routes>
          <Route element={<Shell />}>
            <Route path="brand" element={<div>brand page</div>} />
          </Route>
        </Routes>
      ),
    })
    expect(await screen.findByText('brand page')).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Settings' })).toHaveClass('text-foreground')
  })
})

it('members see no admin links', async () => {
  mock('member')
  renderApp(null, { routes: app() })
  expect(await screen.findByText('page body')).toBeInTheDocument()
  expect(screen.queryByRole('link', { name: 'Platforms' })).not.toBeInTheDocument()
  expect(screen.queryByRole('link', { name: 'Publishing' })).not.toBeInTheDocument()
})

/** A window below `md`; `set(true)` widens it to desktop and fires `change`. */
function mobile() {
  const listeners = new Set<() => void>()
  const query = {
    matches: false,
    addEventListener: (_: 'change', listener: () => void) => listeners.add(listener),
    removeEventListener: (_: 'change', listener: () => void) => listeners.delete(listener),
  }
  Object.defineProperty(window, 'matchMedia', { configurable: true, value: () => query })
  return {
    set(matches: boolean) {
      query.matches = matches
      listeners.forEach((listener) => {
        listener()
      })
    },
  }
}

describe('pinned and unpinned sidebar', () => {
  afterEach(() => {
    Reflect.deleteProperty(window, 'matchMedia')
  })

  it('pins by default with a resize handle', async () => {
    mock('member')
    renderApp(null, { routes: app() })
    expect(await screen.findByRole('separator', { name: 'Resize sidebar' })).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Unpin sidebar' })).toBeInTheDocument()
    expect(screen.queryByRole('button', { name: 'Open menu' })).not.toBeInTheDocument()
  })

  it('unpins, remembers it, and opens over the content from the edge', async () => {
    mock('member')
    const view = renderApp(null, { routes: app() })
    await userEvent.click(await screen.findByRole('button', { name: 'Unpin sidebar' }))
    expect(screen.queryByRole('separator', { name: 'Resize sidebar' })).not.toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Open menu' })).toHaveFocus()
    expect(localStorage.getItem(PINNED_KEY)).toBe('false')
    await userEvent.hover(screen.getByTestId('sidebar-edge'))
    const sheet = await screen.findByRole('dialog')
    expect(within(sheet).getByRole('link', { name: /home/i })).toBeInTheDocument()
    view.unmount()
    renderApp(null, { routes: app() })
    expect(await screen.findByTestId('sidebar-edge')).toBeInTheDocument()
  })

  it('hovering the edge leaves focus on the page', async () => {
    localStorage.setItem(PINNED_KEY, 'false')
    mock('member')
    renderApp(null, { routes: app(<input aria-label="Draft" />) })
    const draft = await screen.findByRole('textbox', { name: 'Draft' })
    await userEvent.click(draft)
    await userEvent.hover(screen.getByTestId('sidebar-edge'))
    await screen.findByRole('dialog')
    expect(draft).toHaveFocus()
  })

  it('does not reopen from the edge until the pointer has been over the page', async () => {
    localStorage.setItem(PINNED_KEY, 'false')
    mock('member')
    renderApp(null, { routes: app() })
    const edge = await screen.findByTestId('sidebar-edge')
    await userEvent.hover(edge)
    await screen.findByRole('dialog')
    await userEvent.keyboard('{Escape}')
    await waitFor(() => {
      expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
    })
    // A browser fires `pointerenter` again when the sheet leaves from under a cursor at the edge.
    await userEvent.unhover(edge)
    await userEvent.hover(edge)
    expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
    await userEvent.hover(screen.getByText('page body'))
    await userEvent.hover(edge)
    expect(await screen.findByRole('dialog')).toBeInTheDocument()
  })

  /** Longer than the overlay's auto-hide delay. */
  const pastAutoHide = () => new Promise((resolve) => setTimeout(resolve, 500))

  // These tests share one `userEvent.setup()`: the direct API starts every call from a fresh
  // pointer, so moving off the sheet would never fire a leave.
  it('hides an edge-opened overlay when the pointer leaves it', async () => {
    const user = userEvent.setup()
    localStorage.setItem(PINNED_KEY, 'false')
    mock('member')
    renderApp(null, { routes: app() })
    await user.hover(await screen.findByTestId('sidebar-edge'))
    await user.hover(await screen.findByRole('dialog'))
    await user.hover(screen.getByText('page body'))
    await waitFor(() => {
      expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
    })
  })

  it('keeps an edge-opened overlay when the pointer comes back in time', async () => {
    const user = userEvent.setup()
    localStorage.setItem(PINNED_KEY, 'false')
    mock('member')
    renderApp(null, { routes: app() })
    await user.hover(await screen.findByTestId('sidebar-edge'))
    const sheet = await screen.findByRole('dialog')
    await user.hover(sheet)
    await user.hover(screen.getByText('page body'))
    await user.hover(sheet)
    await pastAutoHide()
    expect(screen.getByRole('dialog')).toBeInTheDocument()
  })

  it('keeps an edge-opened overlay once the user clicks inside it', async () => {
    const user = userEvent.setup()
    localStorage.setItem(PINNED_KEY, 'false')
    mock('member')
    renderApp(null, { routes: app() })
    await user.hover(await screen.findByTestId('sidebar-edge'))
    await user.click(await screen.findByRole('dialog'))
    await user.hover(screen.getByText('page body'))
    await pastAutoHide()
    expect(screen.getByRole('dialog')).toBeInTheDocument()
  })

  it('keeps a menu-opened overlay when the pointer leaves it', async () => {
    const user = userEvent.setup()
    localStorage.setItem(PINNED_KEY, 'false')
    mock('member')
    renderApp(null, { routes: app() })
    await user.click(await screen.findByRole('button', { name: 'Open menu' }))
    await user.hover(await screen.findByRole('dialog'))
    await user.hover(screen.getByText('page body'))
    await pastAutoHide()
    expect(screen.getByRole('dialog')).toBeInTheDocument()
  })

  // jsdom has no layout, so these check the classes; the browser check measures the real thing.
  it('keeps the overlay user card below the part that scrolls', async () => {
    localStorage.setItem(PINNED_KEY, 'false')
    mock('member')
    renderApp(null, { routes: app() })
    await userEvent.click(await screen.findByRole('button', { name: 'Open menu' }))
    const dialog = await screen.findByRole('dialog')
    expect(dialog).toHaveClass('py-6')
    expect(dialog).not.toHaveClass('overflow-y-auto')
    const scroll = within(dialog).getByTestId('sidebar-scroll')
    expect(scroll).toHaveClass('flex-1', 'min-h-0', 'overflow-y-auto')
    expect(within(scroll).getByRole('navigation', { name: 'Main' })).toBeInTheDocument()
    expect(within(scroll).queryByRole('button', { name: 'Sign out' })).toBeNull()
    expect(within(dialog).getByRole('button', { name: 'Sign out' })).toBeInTheDocument()
  })

  it('keeps the docked user card at the bottom, outside the part that scrolls', async () => {
    mock('member')
    renderApp(null, { routes: app() })
    await screen.findByRole('separator', { name: 'Resize sidebar' })
    const aside = screen.getByRole('complementary')
    expect(aside).toHaveClass('h-full', 'py-6')
    const scroll = within(aside).getByTestId('sidebar-scroll')
    expect(scroll).toHaveClass('flex-1', 'min-h-0', 'overflow-y-auto')
    expect(within(scroll).queryByRole('button', { name: 'Sign out' })).toBeNull()
    expect(within(aside).getByRole('button', { name: 'Sign out' })).toBeInTheDocument()
  })

  it('pinning from the overlay closes it, docks the sidebar, and keeps focus nearby', async () => {
    localStorage.setItem(PINNED_KEY, 'false')
    mock('member')
    renderApp(null, { routes: app() })
    await userEvent.click(await screen.findByRole('button', { name: 'Open menu' }))
    await userEvent.click(within(await screen.findByRole('dialog')).getByRole('button', { name: 'Pin sidebar' }))
    await waitFor(() => {
      expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
    })
    expect(screen.getByRole('separator', { name: 'Resize sidebar' })).toBeInTheDocument()
    expect(screen.getByRole('button', { name: 'Unpin sidebar' })).toHaveFocus()
  })

  it('keeps the page state across unpin and pin', async () => {
    mock('member')
    renderApp(null, { routes: app(<input aria-label="Draft" />) })
    // jsdom has no layout: every rectangle is empty, so the library takes any pointer press for a
    // press on its handle and focuses that. Focus the field directly instead of clicking it.
    const draft = await screen.findByRole('textbox', { name: 'Draft' })
    act(() => {
      draft.focus()
    })
    await userEvent.keyboard('hello')
    await userEvent.click(screen.getByRole('button', { name: 'Unpin sidebar' }))
    await userEvent.click(screen.getByRole('button', { name: 'Open menu' }))
    await userEvent.click(within(await screen.findByRole('dialog')).getByRole('button', { name: 'Pin sidebar' }))
    expect(screen.getByRole('textbox', { name: 'Draft' })).toHaveValue('hello')
  })

  it('closes the overlay on navigation', async () => {
    localStorage.setItem(PINNED_KEY, 'false')
    mock('member')
    renderApp(null, { routes: app() })
    await userEvent.click(await screen.findByRole('button', { name: 'Open menu' }))
    await userEvent.click(within(await screen.findByRole('dialog')).getByRole('link', { name: /home/i }))
    await waitFor(() => {
      expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
    })
  })

  it('opens the overlay at the saved width, clamped', async () => {
    localStorage.setItem(PINNED_KEY, 'false')
    localStorage.setItem(SIDEBAR_LAYOUT_KEY, JSON.stringify({ sidebar: 95, content: 5 }))
    mock('member')
    renderApp(null, { routes: app() })
    await userEvent.click(await screen.findByRole('button', { name: 'Open menu' }))
    expect((await screen.findByRole('dialog')).style.getPropertyValue('--sidebar-overlay')).toBe('90vw')
  })

  it('unpinning keeps the saved width', async () => {
    localStorage.setItem(SIDEBAR_LAYOUT_KEY, JSON.stringify({ sidebar: 33, content: 67 }))
    mock('member')
    renderApp(null, { routes: app() })
    await userEvent.click(await screen.findByRole('button', { name: 'Unpin sidebar' }))
    expect(JSON.parse(localStorage.getItem(SIDEBAR_LAYOUT_KEY) ?? '{}')).toMatchObject({ sidebar: 33 })
    await userEvent.click(screen.getByRole('button', { name: 'Open menu' }))
    expect((await screen.findByRole('dialog')).style.getPropertyValue('--sidebar-overlay')).toBe('33vw')
  })

  it.each(['{bad', 'null'])('renders pinned when the saved layout is %s', async (saved) => {
    localStorage.setItem(SIDEBAR_LAYOUT_KEY, saved)
    mock('member')
    renderApp(null, { routes: app() })
    expect(await screen.findByRole('separator', { name: 'Resize sidebar' })).toBeInTheDocument()
  })

  it('keeps the modal sheet on mobile, and closes it when the window widens', async () => {
    const query = mobile()
    mock('member')
    renderApp(null, { routes: app() })
    expect(screen.queryByRole('separator', { name: 'Resize sidebar' })).not.toBeInTheDocument()
    await userEvent.click(await screen.findByRole('button', { name: 'Open menu' }))
    const sheet = await screen.findByRole('dialog')
    expect(within(sheet).queryByRole('button', { name: /pin sidebar/i })).not.toBeInTheDocument()
    expect(within(sheet).getByRole('button', { name: 'Close' })).toBeInTheDocument()
    act(() => {
      query.set(true)
    })
    await waitFor(() => {
      expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
    })
    expect(screen.getByRole('separator', { name: 'Resize sidebar' })).toBeInTheDocument()
  })
})

describe('in a right-to-left language', () => {
  beforeEach(() => {
    document.documentElement.dir = 'rtl'
  })
  afterEach(() => {
    document.documentElement.dir = 'ltr'
  })

  it('keeps the switcher and banner on logical edges', async () => {
    mock('member')
    const { container } = renderApp(null, { routes: app(), actAs: OLIVE, workspaces })
    await screen.findByRole('combobox', { name: 'Workspace' })
    await screen.findByText(/You are working in/)
    expect(container.querySelector('[class*="ml-"], [class*="mr-"], [class~="left-0"], [class~="right-0"]')).toBeNull()
    expect(container.querySelector('[class*="ms-"], [class*="me-"], [class*="ps-"], [class*="pe-"]')).not.toBeNull()
  })
})

describe('AI providers item', () => {
  const withAi = () => {
    server.use(http.get(`${API}/api/v1/ai/presets`, () => HttpResponse.json([])))
  }
  const acting = (level: 'view' | 'edit' | 'publish') => ({
    actAs: OLIVE,
    workspaces: [ownWorkspaceFixture(), delegatedWorkspaceFixture(OLIVE, { level })],
  })

  it('shows for the owner and for an edit delegate when the server has AI', async () => {
    mock('member')
    withAi()
    const { unmount } = renderApp(null, { routes: app() })
    expect(await screen.findByRole('link', { name: 'AI providers' })).toHaveAttribute('href', '/ai')
    unmount()
    renderApp(null, { routes: app(), ...acting('edit') })
    expect(await screen.findByRole('link', { name: 'AI providers' })).toBeInTheDocument()
  })

  it('view delegate has no AI providers nav item', async () => {
    mock('member')
    withAi()
    renderApp(null, { routes: app(), ...acting('view') })
    expect(await screen.findByText('page body')).toBeInTheDocument()
    expect(screen.queryByRole('link', { name: 'AI providers' })).not.toBeInTheDocument()
  })

  it('is absent on a server without AI', async () => {
    mock('member')
    renderApp(null, { routes: app() })
    expect(await screen.findByText('page body')).toBeInTheDocument()
    await screen.findByRole('link', { name: 'Delegations' })
    expect(screen.queryByRole('link', { name: 'AI providers' })).not.toBeInTheDocument()
  })
})
