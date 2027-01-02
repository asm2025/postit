import { act, fireEvent, screen, waitFor, within } from '@testing-library/react'
import userEvent from '@testing-library/user-event'
import { http, HttpResponse } from 'msw'
import type { ReactElement } from 'react'
import { Route, Routes } from 'react-router'
import { vi } from 'vitest'
import { PINNED_KEY, SIDEBAR_LAYOUT_KEY } from '@/components/shell/sidebarLayout'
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

/** Opens the account menu on the user card and returns it. */
async function openAccountMenu(user = userEvent.setup(), within_: HTMLElement = document.body) {
  const card = await within(within_).findByRole('button', { name: /^Test User/ })
  // jsdom has no layout, so the resize library takes any pointer press for a press on its handle
  // and swallows it; open the menu from the keyboard instead.
  act(() => {
    card.focus()
  })
  await user.keyboard('{Enter}')
  return screen.findByRole('menu')
}

/** The menu's item names, in order, without the counts. */
function itemNames(menu: HTMLElement) {
  return within(menu)
    .getAllByRole('menuitem')
    .map((item) => item.firstChild?.nextSibling?.textContent ?? item.textContent)
}

it.each(['member', 'admin'] as const)(
  'lists only the publishing pages in the sidebar, in order, for a %s',
  async (role) => {
    mock(role)
    renderApp(null, { routes: app() })
    const nav = await screen.findByRole('navigation', { name: 'Main' })
    await screen.findByText('page body')
    expect(
      within(nav)
        .getAllByRole('link')
        .map((l) => [l.textContent, l.getAttribute('href')]),
    ).toEqual([
      ['Home', '/'],
      ['Compose', '/compose'],
      ['Queue', '/queue'],
      ['Calendar', '/calendar'],
      ['History', '/history'],
      ['Media', '/media'],
      ['Campaigns', '/campaigns'],
      ['Contacts', '/contacts'],
      ['Accounts', '/accounts'],
      ['Notifications', '/notifications'],
    ])
  },
)

it('the account menu holds the final D4 pages, in order, for an admin on a server with AI', async () => {
  mock('admin')
  server.use(http.get(`${API}/api/v1/ai/presets`, () => HttpResponse.json([])))
  renderApp(null, { routes: app() })
  await screen.findByText('page body')
  const menu = await openAccountMenu()
  const settings = within(menu).getByRole('group', { name: 'Settings' })
  await within(settings).findByRole('menuitem', { name: 'AI providers' })
  expect(itemNames(settings)).toEqual(['Profile and preferences', 'Brand profile', 'AI providers', 'Delegations'])
  expect(itemNames(within(menu).getByRole('group', { name: 'Admin' }))).toEqual([
    'Users',
    'Platforms',
    'Publishing',
    'Audit',
    'Jobs',
  ])
})

describe('account menu', () => {
  it('lists the settings pages, then signing out last after a separator', async () => {
    mock('member')
    renderApp(null, { routes: app() })
    const menu = await openAccountMenu()
    expect(itemNames(menu)).toEqual(['Profile and preferences', 'Brand profile', 'Delegations', 'Sign out'])
    expect(within(menu).getByRole('menuitem', { name: 'Brand profile' })).toHaveAttribute('href', '/brand')
    expect(within(menu).getByRole('group', { name: 'Settings' })).toBeInTheDocument()
    const signOut = within(menu).getByRole('menuitem', { name: 'Sign out' })
    expect(signOut.previousElementSibling).toHaveAttribute('role', 'separator')
    expect(signOut.nextElementSibling).toBeNull()
    // The card already shows the email, so the menu does not repeat it.
    expect(within(menu).queryByText('user@postit.com')).toBeNull()
  })

  it('signs out from the menu', async () => {
    mock('member')
    const signOut = vi.fn()
    const user = userEvent.setup()
    renderApp(null, { routes: app(), session: { signOut } })
    const menu = await openAccountMenu(user)
    await user.click(within(menu).getByRole('menuitem', { name: 'Sign out' }))
    await waitFor(() => {
      expect(signOut).toHaveBeenCalled()
    })
  })

  it('shows admins the admin pages with their counts, and members none', async () => {
    mock('admin')
    const { unmount } = renderApp(null, { routes: app() })
    // The counts are inside the closed menu, so the card says there is something to look at.
    expect(await screen.findByRole('button', { name: /^Test User.*needs attention$/ })).toBeInTheDocument()
    const menu = await openAccountMenu()
    const admin = within(menu).getByRole('group', { name: 'Admin' })
    expect(itemNames(admin)).toEqual(['Users', 'Platforms', 'Publishing', 'Audit', 'Jobs'])
    expect(within(admin).getByRole('menuitem', { name: /^Users\s*3\s*waiting for approval$/ })).toHaveAttribute(
      'href',
      '/users',
    )
    expect(within(admin).getByRole('menuitem', { name: 'Platforms' })).toHaveAttribute('href', '/admin/platforms')
    expect(within(admin).getByRole('menuitem', { name: 'Publishing' })).toHaveAttribute('href', '/admin/publishing')
    // The count is announced with its meaning, not as a bare number.
    expect(within(admin).getByRole('menuitem', { name: /^Jobs\s*5\s*failed jobs$/ })).toHaveAttribute('href', '/jobs')
    unmount()

    mock('member')
    renderApp(null, { routes: app() })
    expect(await screen.findByRole('button', { name: /^Test User/ })).not.toHaveAccessibleName(/needs attention/)
    const memberMenu = await openAccountMenu()
    expect(within(memberMenu).queryByRole('group', { name: 'Admin' })).toBeNull()
    expect(within(memberMenu).queryByRole('menuitem', { name: /Users|Jobs|Platforms/ })).toBeNull()
  })

  it('marks the current page', async () => {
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
    const menu = await openAccountMenu()
    expect(within(menu).getByRole('menuitem', { name: 'Brand profile' })).toHaveAttribute('aria-current', 'page')
    expect(within(menu).getByRole('menuitem', { name: 'Delegations' })).not.toHaveAttribute('aria-current')
  })

  it('shows the environment outside production only', async () => {
    mock('member')
    const { unmount } = renderApp(null, { routes: app(), env: 'qa' })
    const env = await screen.findByTestId('sidebar-env')
    const scroll = screen.getByTestId('sidebar-scroll')
    expect(env).toHaveTextContent('qa')
    expect(env).toHaveClass('px-3')
    expect(scroll.contains(env)).toBe(false)
    expect(env.compareDocumentPosition(scroll) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
    unmount()

    localStorage.setItem(PINNED_KEY, 'false')
    const overlayView = renderApp(null, { routes: app(), env: 'qa' })
    await userEvent.click(await screen.findByRole('button', { name: 'Open menu' }))
    const dialog = await screen.findByRole('dialog')
    const overlayEnv = within(dialog).getByTestId('sidebar-env')
    const overlayScroll = within(dialog).getByTestId('sidebar-scroll')
    expect(overlayEnv).toHaveTextContent('qa')
    expect(overlayScroll.contains(overlayEnv)).toBe(false)
    expect(overlayEnv.compareDocumentPosition(overlayScroll) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy()
    overlayView.unmount()

    localStorage.removeItem(PINNED_KEY)
    renderApp(null, { routes: app(), env: 'production' })
    await screen.findByRole('button', { name: /^Test User/ })
    expect(screen.queryByTestId('sidebar-env')).toBeNull()
    expect(screen.queryByText('production')).toBeNull()
  })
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

it('two owners with one name are told apart by email, and every owner shows their email on hover', async () => {
  mock('member')
  const twin = '00000000-0000-7000-8000-0000000000f2'
  const sameName = [
    ownWorkspaceFixture(),
    delegatedWorkspaceFixture(OLIVE, {
      level: 'edit',
      owner: { id: OLIVE, display_name: 'Sam Lee', status: 'active', email: 'sam@shop.test' },
    }),
    delegatedWorkspaceFixture(twin, {
      level: 'view',
      owner: { id: twin, display_name: 'sam lee', status: 'active', email: 'sam@cafe.test' },
    }),
    delegatedWorkspaceFixture(LIMITED, {
      owner: { id: LIMITED, display_name: 'Lena Limited', status: 'active', email: 'lena@example.test' },
    }),
  ]
  renderApp(null, { routes: app(), actAs: OLIVE, workspaces: sameName })
  const trigger = await screen.findByRole('combobox', { name: 'Workspace' })
  expect(trigger).toHaveTextContent(/^Sam Lee \(sam@shop\.test\)'s workspace$/)
  expect(trigger).toHaveAttribute('title', "Sam Lee (sam@shop.test)'s workspace · Can edit\nsam@shop.test")
  const banner = (await screen.findByText(/You are working in/)).closest<HTMLElement>('[role="status"]')
  expect(banner).toHaveTextContent("You are working in Sam Lee (sam@shop.test)'s workspace (Can edit)")

  await userEvent.click(trigger)
  const list = await screen.findByRole('listbox')
  expect(within(list).getByRole('option', { name: "sam lee (sam@cafe.test)'s workspace · View only" })).toHaveAttribute(
    'title',
    'sam@cafe.test',
  )
  // A unique name stays short; its email is only the hover text.
  expect(within(list).getByRole('option', { name: /^Lena Limited's workspace/ })).toHaveAttribute(
    'title',
    'lena@example.test',
  )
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

it('Delegations is in the menu in every workspace, delegated too', async () => {
  mock('member')
  const { unmount } = renderApp(null, { routes: app(), workspaces })
  let menu = await openAccountMenu()
  expect(within(menu).getByRole('menuitem', { name: 'Delegations' })).toHaveAttribute('href', '/delegations')
  unmount()
  renderApp(null, { routes: app(), actAs: OLIVE, workspaces })
  menu = await openAccountMenu()
  expect(within(menu).getByRole('menuitem', { name: 'Delegations' })).toBeInTheDocument()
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
    expect(await within(dialog).findByRole('button', { name: /^Test User/ })).toBeInTheDocument()
    expect(within(scroll).queryByRole('button', { name: /^Test User/ })).toBeNull()
  })

  it('choosing a page in the overlay menu closes the overlay', async () => {
    const user = userEvent.setup()
    localStorage.setItem(PINNED_KEY, 'false')
    mock('member')
    renderApp(null, { routes: app() })
    await user.click(await screen.findByRole('button', { name: 'Open menu' }))
    const dialog = await screen.findByRole('dialog')
    const menu = await openAccountMenu(user, dialog)
    await user.click(within(menu).getByRole('menuitem', { name: 'Brand profile' }))
    await waitFor(() => {
      expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
    })
  })

  it('keeps the docked user card at the bottom, outside the part that scrolls', async () => {
    mock('member')
    renderApp(null, { routes: app() })
    await screen.findByRole('separator', { name: 'Resize sidebar' })
    const aside = screen.getByRole('complementary')
    expect(aside).toHaveClass('h-full', 'py-6')
    const scroll = within(aside).getByTestId('sidebar-scroll')
    expect(scroll).toHaveClass('flex-1', 'min-h-0', 'overflow-y-auto')
    expect(await within(aside).findByRole('button', { name: /^Test User/ })).toBeInTheDocument()
    expect(within(scroll).queryByRole('button', { name: /^Test User/ })).toBeNull()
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
    expect(within(sheet).queryByRole('separator', { name: 'Resize sidebar' })).not.toBeInTheDocument()
    expect(within(sheet).getByRole('button', { name: 'Close' })).toBeInTheDocument()
    act(() => {
      query.set(true)
    })
    await waitFor(() => {
      expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
    })
    expect(screen.getByRole('separator', { name: 'Resize sidebar' })).toBeInTheDocument()
  })

  describe('resizing the unpinned overlay', () => {
    const originalInnerWidth = window.innerWidth

    afterEach(() => {
      vi.restoreAllMocks()
      Object.defineProperty(window, 'innerWidth', { configurable: true, value: originalInnerWidth })
      document.documentElement.dir = 'ltr'
    })

    it('renders a resize handle on desktop overlay with bounds', async () => {
      localStorage.setItem(PINNED_KEY, 'false')
      localStorage.setItem(SIDEBAR_LAYOUT_KEY, JSON.stringify({ sidebar: 28, content: 72 }))
      mock('member')
      renderApp(null, { routes: app() })
      await userEvent.click(await screen.findByRole('button', { name: 'Open menu' }))
      const handle = within(await screen.findByRole('dialog')).getByRole('separator', { name: 'Resize sidebar' })
      expect(handle).toHaveAttribute('aria-valuemin', '15')
      expect(handle).toHaveAttribute('aria-valuemax', '90')
      expect(handle).toHaveAttribute('aria-valuenow', '28')
    })

    it('resizes via pointer drag, clamps, persists, and stops edge auto-hide', async () => {
      const user = userEvent.setup()
      Object.defineProperty(window, 'innerWidth', { configurable: true, value: 1000 })
      localStorage.setItem(PINNED_KEY, 'false')
      mock('member')
      renderApp(null, { routes: app() })
      await user.hover(await screen.findByTestId('sidebar-edge'))
      const dialog = await screen.findByRole('dialog')
      const handle = within(dialog).getByTestId('sidebar-overlay-handle')

      fireEvent.pointerDown(handle, { button: 0, clientX: 200, pointerId: 1 })
      fireEvent.pointerMove(window, { clientX: 950, pointerId: 1 })
      expect(dialog.style.getPropertyValue('--sidebar-overlay')).toBe('90vw')
      fireEvent.pointerMove(window, { clientX: 50, pointerId: 1 })
      expect(dialog.style.getPropertyValue('--sidebar-overlay')).toBe('15vw')
      fireEvent.pointerMove(window, { clientX: 400, pointerId: 1 })
      expect(dialog.style.getPropertyValue('--sidebar-overlay')).toBe('40vw')
      fireEvent.pointerUp(window, { clientX: 400, pointerId: 1 })

      expect(JSON.parse(localStorage.getItem(SIDEBAR_LAYOUT_KEY) ?? '{}')).toEqual({ sidebar: 40, content: 60 })
      await user.hover(screen.getByText('page body'))
      await pastAutoHide()
      expect(screen.getByRole('dialog')).toBeInTheDocument()
    })

    it('resizes from the right edge in RTL', async () => {
      document.documentElement.dir = 'rtl'
      Object.defineProperty(window, 'innerWidth', { configurable: true, value: 1000 })
      localStorage.setItem(PINNED_KEY, 'false')
      mock('member')
      renderApp(null, { routes: app() })
      await userEvent.click(await screen.findByRole('button', { name: 'Open menu' }))
      const dialog = await screen.findByRole('dialog')
      const handle = within(dialog).getByTestId('sidebar-overlay-handle')

      fireEvent.pointerDown(handle, { button: 0, clientX: 800, pointerId: 1 })
      fireEvent.pointerMove(window, { clientX: 650, pointerId: 1 })
      fireEvent.pointerUp(window, { clientX: 650, pointerId: 1 })

      expect(dialog.style.getPropertyValue('--sidebar-overlay')).toBe('35vw')
      expect(JSON.parse(localStorage.getItem(SIDEBAR_LAYOUT_KEY) ?? '{}')).toEqual({ sidebar: 35, content: 65 })
    })

    it('resizes via keyboard arrows, Home, and End in LTR and RTL', async () => {
      localStorage.setItem(PINNED_KEY, 'false')
      localStorage.setItem(SIDEBAR_LAYOUT_KEY, JSON.stringify({ sidebar: 30, content: 70 }))
      mock('member')
      renderApp(null, { routes: app() })
      await userEvent.click(await screen.findByRole('button', { name: 'Open menu' }))
      const dialog = await screen.findByRole('dialog')
      const handle = within(dialog).getByRole('separator', { name: 'Resize sidebar' })

      fireEvent.keyDown(handle, { key: 'ArrowRight' })
      expect(dialog.style.getPropertyValue('--sidebar-overlay')).toBe('35vw')
      expect(handle).toHaveAttribute('aria-valuenow', '35')

      fireEvent.keyDown(handle, { key: 'ArrowLeft' })
      expect(dialog.style.getPropertyValue('--sidebar-overlay')).toBe('30vw')

      document.documentElement.dir = 'rtl'
      fireEvent.keyDown(handle, { key: 'ArrowLeft' })
      expect(dialog.style.getPropertyValue('--sidebar-overlay')).toBe('35vw')
      fireEvent.keyDown(handle, { key: 'ArrowRight' })
      expect(dialog.style.getPropertyValue('--sidebar-overlay')).toBe('30vw')

      fireEvent.keyDown(handle, { key: 'End' })
      expect(dialog.style.getPropertyValue('--sidebar-overlay')).toBe('90vw')
      expect(JSON.parse(localStorage.getItem(SIDEBAR_LAYOUT_KEY) ?? '{}')).toEqual({ sidebar: 90, content: 10 })

      fireEvent.keyDown(handle, { key: 'Home' })
      expect(dialog.style.getPropertyValue('--sidebar-overlay')).toBe('15vw')
      expect(JSON.parse(localStorage.getItem(SIDEBAR_LAYOUT_KEY) ?? '{}')).toEqual({ sidebar: 15, content: 85 })
    })

    it('persists the resized unpinned width when pinning', async () => {
      Object.defineProperty(window, 'innerWidth', { configurable: true, value: 1000 })
      localStorage.setItem(PINNED_KEY, 'false')
      mock('member')
      renderApp(null, { routes: app() })
      await userEvent.click(await screen.findByRole('button', { name: 'Open menu' }))
      const dialog = await screen.findByRole('dialog')
      const handle = within(dialog).getByTestId('sidebar-overlay-handle')

      fireEvent.pointerDown(handle, { button: 0, clientX: 200, pointerId: 1 })
      fireEvent.pointerMove(window, { clientX: 450, pointerId: 1 })
      fireEvent.pointerUp(window, { clientX: 450, pointerId: 1 })
      expect(dialog.style.getPropertyValue('--sidebar-overlay')).toBe('45vw')

      await userEvent.click(within(dialog).getByRole('button', { name: 'Pin sidebar' }))
      await waitFor(() => {
        expect(screen.queryByRole('dialog')).not.toBeInTheDocument()
      })
      expect(JSON.parse(localStorage.getItem(SIDEBAR_LAYOUT_KEY) ?? '{}')).toEqual({ sidebar: 45, content: 55 })
      expect(screen.getByRole('separator', { name: 'Resize sidebar' })).toBeInTheDocument()
    })

    it('docks at the unpinned width after an earlier docked resize', async () => {
      // The library reports no layout for a group without a size, and jsdom gives every element none.
      vi.spyOn(HTMLElement.prototype, 'offsetWidth', 'get').mockReturnValue(500)
      localStorage.setItem(SIDEBAR_LAYOUT_KEY, JSON.stringify({ sidebar: 20, content: 80 }))
      mock('member')
      renderApp(null, { routes: app() })
      const docked = await screen.findByRole('separator', { name: 'Resize sidebar' })
      fireEvent.keyDown(docked, { key: 'ArrowRight' })
      expect(JSON.parse(localStorage.getItem(SIDEBAR_LAYOUT_KEY) ?? '{}')).toEqual({ sidebar: 25, content: 75 })

      fireEvent.click(screen.getByRole('button', { name: 'Unpin sidebar' }))
      fireEvent.click(screen.getByRole('button', { name: 'Open menu' }))
      const dialog = await screen.findByRole('dialog')
      fireEvent.keyDown(within(dialog).getByRole('separator', { name: 'Resize sidebar' }), { key: 'End' })
      expect(JSON.parse(localStorage.getItem(SIDEBAR_LAYOUT_KEY) ?? '{}')).toEqual({ sidebar: 90, content: 10 })

      fireEvent.click(within(dialog).getByRole('button', { name: 'Pin sidebar' }))
      await waitFor(() => {
        expect(screen.getByRole('separator', { name: 'Resize sidebar' })).toHaveAttribute('aria-valuenow', '90')
      })
      expect(JSON.parse(localStorage.getItem(SIDEBAR_LAYOUT_KEY) ?? '{}')).toEqual({ sidebar: 90, content: 10 })
    })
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
    let menu = await openAccountMenu()
    expect(await within(menu).findByRole('menuitem', { name: 'AI providers' })).toHaveAttribute('href', '/ai')
    unmount()
    renderApp(null, { routes: app(), ...acting('edit') })
    menu = await openAccountMenu()
    expect(await within(menu).findByRole('menuitem', { name: 'AI providers' })).toBeInTheDocument()
  })

  it('view delegate has no AI providers nav item', async () => {
    mock('member')
    withAi()
    renderApp(null, { routes: app(), ...acting('view') })
    const menu = await openAccountMenu()
    await within(menu).findByRole('menuitem', { name: 'Delegations' })
    expect(within(menu).queryByRole('menuitem', { name: 'AI providers' })).not.toBeInTheDocument()
  })

  it('is absent on a server without AI', async () => {
    mock('member')
    renderApp(null, { routes: app() })
    const menu = await openAccountMenu()
    await within(menu).findByRole('menuitem', { name: 'Delegations' })
    expect(within(menu).queryByRole('menuitem', { name: 'AI providers' })).not.toBeInTheDocument()
  })
})

describe('legal footer', () => {
  it('renders the enabled legal links in the shell footer', async () => {
    mock('member')
    renderApp(null, { routes: app(), legal: { privacy: true, terms: false, data_deletion: true } })
    await screen.findByText('page body')
    const nav = await screen.findByRole('navigation', { name: 'Legal' })
    expect(nav.closest('footer')).not.toBeNull()
    expect(
      within(nav)
        .getAllByRole('link')
        .map((link) => link.textContent),
    ).toEqual(['Privacy policy', 'Data deletion'])
  })

  it('omits the legal footer when no pages are configured', async () => {
    mock('member')
    renderApp(null, { routes: app() })
    await screen.findByText('page body')
    expect(screen.queryByRole('navigation', { name: 'Legal' })).not.toBeInTheDocument()
  })
})
