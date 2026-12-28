import { expect, test, type Browser, type Locator, type Page } from '@playwright/test'
import { STACK } from '../playwright.config.ts'
import { composePost, connectMock, login, offerPlatforms, OWNER, ownerPassword, signedIn } from './support.ts'

test.skip(!process.env.POSTIT_E2E, 'opt-in: needs the dev stack (cargo dev, for the mock platforms) and Zitadel')

// The D5 slice end to end: schedule a mock post for tomorrow, drag its block a day in Month, open it from its menu,
// drag posts by day and time in Week, scroll narrow grids sideways with mouse and touch, and keep the toolbar still.
// Fixed data covers the narrow layouts, the clock ticks, starting a post from a slot, and the screenshots.
test.describe.configure({ mode: 'serial' })

const RUN = Date.now().toString(36)
const ACCOUNT = `e2e-cal-${RUN}`
const POST = `Calendar drag check, e2e run ${RUN}`
const FIXED_NOW = new Date('2026-12-20T03:00:00Z')
const FRIDAY_JOB = '018f0000-0000-7000-8000-000000000003'
const WEEK_DOWN_JOB = '018f0000-0000-7000-8000-000000000004'
const WEEK_SIDEWAYS_JOB = '018f0000-0000-7000-8000-000000000005'

type Dir = 'ltr' | 'rtl'
type CalendarView = 'month' | 'week' | 'workweek' | 'agenda'

const VIEW_LABEL: Record<CalendarView, string> = {
  month: 'Month',
  week: 'Week',
  workweek: 'Work week',
  agenda: 'Agenda',
}

const PERIOD_NOUN: Record<CalendarView, string> = {
  month: 'month',
  week: 'week',
  workweek: 'work week',
  agenda: '30 days',
}

interface FixedItem {
  kind: 'job'
  job_id: string
  post_id: string
  scheduled_at: string
  status: string
  campaign_id: string | null
  campaign_color: string | null
  text_head: string
  account_ids: string[]
  etag: string
}

interface Point {
  x: number
  y: number
}

interface Box {
  x: number
  y: number
  width: number
  height: number
}

interface MoveCall {
  id: string
  body: { at: { local: string; zone: string } }
  ifMatch: string | null
}

interface CdpSession {
  send(method: string, params?: Record<string, unknown>): Promise<unknown>
}

interface ScrollNode {
  scrollHeight: number
  clientHeight: number
  scrollTop: number
  parentElement: ScrollNode | null
}

const BASE_ITEMS: FixedItem[] = [
  {
    kind: 'job',
    job_id: '018f0000-0000-7000-8000-000000000001',
    post_id: '018f0000-0000-7000-8000-000000000011',
    scheduled_at: '2026-12-21T09:00:00Z',
    status: 'scheduled',
    campaign_id: '018f0000-0000-7000-8000-0000000000c1',
    campaign_color: '#e0679f',
    text_head: 'Winter menu launch',
    account_ids: ['018f0000-0000-7000-8000-0000000000a1'],
    etag: '"v1"',
  },
  {
    kind: 'job',
    job_id: '018f0000-0000-7000-8000-000000000002',
    post_id: '018f0000-0000-7000-8000-000000000012',
    scheduled_at: '2026-12-22T15:30:00Z',
    status: 'published',
    campaign_id: null,
    campaign_color: null,
    text_head: 'Morning update',
    account_ids: ['018f0000-0000-7000-8000-0000000000a1'],
    etag: '"v1"',
  },
  {
    kind: 'job',
    job_id: FRIDAY_JOB,
    post_id: '018f0000-0000-7000-8000-000000000013',
    scheduled_at: '2026-12-25T10:00:00Z',
    status: 'scheduled',
    campaign_id: null,
    campaign_color: null,
    text_head: 'Friday offer',
    account_ids: ['018f0000-0000-7000-8000-0000000000a1'],
    etag: '"v1"',
  },
]

function addDays(ymd: string, n: number): string {
  return new Date(Date.parse(`${ymd}T00:00:00Z`) + n * 86_400_000).toISOString().slice(0, 10)
}

/** Takes the browser's zone as the saved preference, so the dialog, the calendar, and the test agree. */
async function useBrowserZone(page: Page) {
  const zone = await page.evaluate(() => Intl.DateTimeFormat().resolvedOptions().timeZone)
  await page.goto('/profile')
  const picker = page.getByRole('combobox', { name: 'Time zone' })
  await expect(picker).toBeVisible()
  const save = page.getByRole('button', { name: `Save ${zone}` })
  if (await save.isVisible()) {
    await save.click()
    await expect(save).toHaveCount(0)
  }
  const ask = page.getByRole('group', { name: 'Time zone question' })
  if (await ask.isVisible()) {
    await ask.getByRole('button', { name: `Use ${zone}` }).click()
    await expect(ask).toHaveCount(0)
  }
  return zone
}

/** A freshly reset database leaves the owner in first-run setup; skipping it once lets the specs use the shell. */
async function skipSetupIfAsked(page: Page) {
  await page.goto('/setup')
  const skip = page.getByRole('button', { name: 'Skip setup' })
  await skip.waitFor({ timeout: 15_000 }).catch(() => undefined)
  if (await skip.isVisible().catch(() => false)) {
    await skip.click()
    await expect(page).toHaveURL(/\/$/)
  }
}

async function waitForShell(page: Page) {
  await expect(
    page.getByRole('button', { name: 'Open menu' }).or(page.getByRole('navigation', { name: 'Main' })),
  ).toBeVisible()
}

/** Signs in with touch enabled, at phone width; the mobile shell keeps its navigation in a closed sheet. */
async function signedInTouch(browser: Browser) {
  const context = await browser.newContext({ ...STACK, hasTouch: true, viewport: { width: 390, height: 844 } })
  const page = await context.newPage()
  await login(page, OWNER, ownerPassword())
  await waitForShell(page)
  return { context, page }
}

async function waitCalendar(page: Page) {
  await expect(page.locator('.postit-calendar-frame')).toBeVisible()
  await expect(page.getByTestId('calendar').getByRole('heading', { level: 2 })).toBeVisible()
}

async function openCalendar(page: Page, view: CalendarView, date = '2026-12-20') {
  await page.goto(`/calendar?view=${view}&date=${date}`)
  await waitCalendar(page)
}

/**
 * Forces right-to-left layout on the English page. The app sets `dir` from the locale at startup, and FullCalendar
 * reads it when it renders, so an RTL spec sets the attribute and moves once between views to make it re-render.
 */
async function setDirection(page: Page, dir: Dir, view: CalendarView) {
  await page.locator('html').evaluate((el, d) => {
    ;(el as unknown as { setAttribute(name: string, value: string): void }).setAttribute('dir', d)
  }, dir)
  if (dir === 'ltr') return
  const other: CalendarView = view === 'month' ? 'week' : 'month'
  await page.getByRole('button', { name: VIEW_LABEL[other], exact: true }).click()
  await expect(page.getByRole('button', { name: VIEW_LABEL[view], exact: true })).toHaveAttribute(
    'aria-pressed',
    'false',
  )
  await page.getByRole('button', { name: VIEW_LABEL[view], exact: true }).click()
  await expect(page.getByRole('button', { name: VIEW_LABEL[view], exact: true })).toHaveAttribute(
    'aria-pressed',
    'true',
  )
  await waitCalendar(page)
}

async function scrollBlockIntoView(block: Locator) {
  await block.evaluate((el) => {
    ;(el as unknown as { scrollIntoView(options: { block: string }): void }).scrollIntoView({ block: 'center' })
  })
}

async function centerOf(block: Locator): Promise<Point & { box: Box }> {
  await scrollBlockIntoView(block)
  await block.page().waitForTimeout(60)
  const box = await block.boundingBox()
  if (!box) throw new Error('calendar block was not laid out')
  return { x: box.x + box.width / 2, y: box.y + box.height / 2, box }
}

async function mouseDrag(page: Page, from: Point, to: Point, steps = 12) {
  await page.mouse.move(from.x, from.y)
  await page.mouse.down()
  await page.waitForTimeout(80)
  for (let i = 1; i <= steps; i++) {
    await page.mouse.move(from.x + ((to.x - from.x) * i) / steps, from.y + ((to.y - from.y) * i) / steps)
    await page.waitForTimeout(20)
  }
  await page.mouse.up()
}

async function dragBlockToCell(page: Page, block: Locator, cell: Locator) {
  const from = await centerOf(block)
  const target = await cell.boundingBox()
  if (!target) throw new Error('calendar cell was not laid out')
  await mouseDrag(page, from, { x: target.x + target.width / 2, y: target.y + target.height / 2 })
}

async function dragBlockToDay(page: Page, block: Locator, ymd: string) {
  await dragBlockToCell(page, block, page.locator(`[role="cell"][data-date="${ymd}"]`).first())
}

async function captureMoves(page: Page): Promise<MoveCall[]> {
  const moves: MoveCall[] = []
  await page.route('**/api/v1/publish-jobs/*', async (route) => {
    if (route.request().method() !== 'PATCH') return route.fallback()
    const url = route.request().url()
    moves.push({
      id: url.split('/').pop() ?? '',
      body: route.request().postDataJSON() as MoveCall['body'],
      ifMatch: route.request().headers()['if-match'] ?? null,
    })
    return route.fulfill({ json: { moved: ['d1'], failed: [] } })
  })
  return moves
}

async function fixedDecember(
  page: Page,
  options: { items?: FixedItem[]; clock?: 'fixed' | 'install'; weekStartsOn?: string } = {},
) {
  if (options.clock === 'install') await page.clock.install({ time: FIXED_NOW })
  else await page.clock.setFixedTime(FIXED_NOW)
  await page.route('**/api/v1/me/preferences', (route) =>
    route.fulfill({
      json: {
        locale: 'en-US',
        timezone: 'UTC',
        // All seven work days keep today (Sunday, Dec 20) on screen in Work week at phone width.
        week_starts_on: options.weekStartsOn ?? 'sunday',
        work_days: ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'],
        email_notifications: true,
        comment_digest: false,
        store_ai_prompts: false,
        checklist_dismissed: false,
        setup_completed_at: '2026-11-01T10:00:00Z',
        switches: [],
      },
    }),
  )
  await page.route('**/api/v1/calendar*', (route) => route.fulfill({ json: { items: options.items ?? BASE_ITEMS } }))
  await page.route('**/api/v1/accounts*', (route) =>
    route.fulfill({
      json: {
        data: [
          {
            id: '018f0000-0000-7000-8000-0000000000a1',
            platform: 'mock',
            display_name: 'Shop',
            remote_account_id: 'remote-1',
            status: 'active',
            test_account: true,
            created_at: '2026-11-01T10:00:00Z',
            updated_at: '2026-11-01T10:00:00Z',
          },
        ],
        page: 1,
        page_size: 100,
        total: 1,
      },
    }),
  )
  await page.route('**/api/v1/accounts/*/publish-options', (route) =>
    route.fulfill({ json: { type: 'object', properties: {}, additionalProperties: false } }),
  )
  await page.route('**/api/v1/platforms', (route) =>
    route.fulfill({
      json: [
        {
          platform: 'mock',
          display_name: 'Mock',
          brand_color: '#336699',
          kind: 'broadcast',
          connect: { method: 'credentials', schema: { type: 'object', properties: {}, additionalProperties: false } },
          guide: { steps: [], url: null },
          capabilities: [],
          config_schema_version: 1,
          formats: [],
          quota_buckets: [],
          options_schema: { type: 'object', properties: {}, additionalProperties: false },
        },
      ],
    }),
  )
  await page.route('**/api/v1/platforms/*/icon', (route) => route.fulfill({ status: 404 }))
  await page.route('**/api/v1/campaigns*', (route) =>
    route.fulfill({
      json: {
        data: [
          {
            id: '018f0000-0000-7000-8000-0000000000c1',
            name: 'Winter',
            archived: false,
            color: '#e0679f',
            created_at: '2026-11-01T10:00:00Z',
            updated_at: '2026-11-01T10:00:00Z',
          },
        ],
        page: 1,
        page_size: 100,
        total: 1,
      },
    }),
  )
  await page.route('**/api/v1/posts/*', (route) => {
    const id = route.request().url().split('/').pop() ?? ''
    return route.fulfill({
      json: {
        id,
        kind: 'post',
        text: 'Full post text',
        link: null,
        tags: [],
        disclose_ai_generated: false,
        campaign_id: null,
        status: 'draft',
        version: 1,
        has_live_history: false,
        created_at: '2026-11-01T10:00:00Z',
        updated_at: '2026-11-01T10:00:00Z',
        media: [],
        targets: [],
        overrides: [],
        last_published: [],
      },
    })
  })
}

function moveLabel(ymd: string, time: string): string {
  const formatted = new Intl.DateTimeFormat('en-US', {
    month: 'short',
    day: 'numeric',
    year: 'numeric',
    hour: 'numeric',
    minute: '2-digit',
    timeZone: 'UTC',
  }).format(new Date(`${ymd}T${time}:00Z`))
  return `Moved to ${formatted}.`
}

async function frameScrollLeft(frame: Locator): Promise<number> {
  return frame.evaluate((el) => (el as unknown as { scrollLeft: number }).scrollLeft)
}

async function waitForScrollToSettle(page: Page, frame: Locator): Promise<number> {
  let last = await frameScrollLeft(frame)
  let stable = 0
  for (let i = 0; i < 50 && stable < 3; i++) {
    await page.waitForTimeout(80)
    const now = await frameScrollLeft(frame)
    if (now === last) stable += 1
    else {
      stable = 0
      last = now
    }
  }
  return last
}

async function cellUnderPoint(page: Page, point: Point): Promise<string | null> {
  return page.evaluate(({ x, y }) => {
    const doc = (
      globalThis as unknown as {
        document: {
          querySelectorAll(selector: string): Iterable<{
            getAttribute(name: string): string | null
            getBoundingClientRect(): { left: number; right: number; top: number; bottom: number }
          }>
        }
      }
    ).document
    for (const el of doc.querySelectorAll('[role="cell"][data-date]')) {
      const rect = el.getBoundingClientRect()
      if (x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom) return el.getAttribute('data-date')
    }
    return null
  }, point)
}

interface VerticalScroll {
  scrollTop: number
  scrollHeight: number
  clientHeight: number
}

async function weekScroller(frame: Locator): Promise<VerticalScroll | null> {
  return frame.evaluate((el) => {
    const root = el as unknown as {
      querySelectorAll(selector: string): Iterable<{ scrollHeight: number; clientHeight: number; scrollTop: number }>
    }
    for (const node of root.querySelectorAll('*')) {
      if (node.scrollHeight > node.clientHeight + 100 && node.clientHeight > 100) {
        return { scrollTop: node.scrollTop, scrollHeight: node.scrollHeight, clientHeight: node.clientHeight }
      }
    }
    return null
  })
}

async function scrollWeekToHour(frame: Locator, hour: number) {
  await frame.evaluate((el, h) => {
    const root = el as unknown as {
      querySelectorAll(selector: string): Iterable<{ scrollHeight: number; clientHeight: number; scrollTop: number }>
    }
    for (const node of root.querySelectorAll('*')) {
      if (node.scrollHeight > node.clientHeight + 100 && node.clientHeight > 100) {
        node.scrollTop = Math.round((node.scrollHeight * h) / 24)
        break
      }
    }
  }, hour)
}

async function swipe(page: Page, cdp: CdpSession, from: Point, to: Point) {
  const steps = 12
  await cdp.send('Input.dispatchTouchEvent', {
    type: 'touchStart',
    touchPoints: [{ x: from.x, y: from.y, id: 1 }],
  })
  for (let i = 1; i <= steps; i++) {
    await cdp.send('Input.dispatchTouchEvent', {
      type: 'touchMove',
      touchPoints: [
        {
          x: from.x + ((to.x - from.x) * i) / steps,
          y: from.y + ((to.y - from.y) * i) / steps,
          id: 1,
        },
      ],
    })
    await page.waitForTimeout(16)
  }
  await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] })
  await page.waitForTimeout(700)
}

async function settleForScreenshot(page: Page) {
  await page.evaluate(async () => {
    const doc = (globalThis as unknown as { document: { fonts?: { ready: Promise<unknown> } } }).document
    await doc.fonts?.ready
  })
  await page.waitForTimeout(250)
}

test('a scheduled post can be dragged to the next day and opened from its menu', async ({ browser }) => {
  test.setTimeout(120_000)
  const owner = await signedIn(browser, OWNER, ownerPassword())
  await skipSetupIfAsked(owner)
  const zone = await useBrowserZone(owner)
  const today = new Intl.DateTimeFormat('sv-SE', { timeZone: zone }).format(new Date())
  const tomorrow = addDays(today, 1)
  const dayAfter = addDays(tomorrow, 1)

  // Only the credential mock: this spec never connects through OAuth, and dev builds register no Mock OAuth.
  await offerPlatforms(owner, ['Mock'])
  await connectMock(owner, ACCOUNT)
  await composePost(owner, ACCOUNT, POST)

  await owner.getByRole('button', { name: 'Publish', exact: true }).click()
  const dialog = owner.getByRole('dialog', { name: 'Publish this post' })
  await dialog.getByRole('radio', { name: 'Later' }).click()
  await dialog.getByLabel('Date').fill(tomorrow)
  // Exact: "Time zone" also matches a plain 'Time' label.
  await dialog.getByLabel('Time', { exact: true }).fill('10:00')
  await dialog.getByRole('checkbox', { name: /publishes for real/ }).check()
  await dialog.getByRole('button', { name: 'Schedule it' }).click()
  await expect(owner.getByText(/Scheduled for/)).toBeVisible()

  await openCalendar(owner, 'month', tomorrow)
  const block = owner.locator(`[role="cell"][data-date="${tomorrow}"] [data-job-id]`).filter({ hasText: POST }).first()
  await expect(block).toBeVisible()
  await expect(block.locator('[data-post-block]')).toBeVisible()
  await dragBlockToDay(owner, block, dayAfter)

  await expect(owner.getByText(/^Moved to /)).toBeVisible()
  const moved = owner.locator(`[role="cell"][data-date="${dayAfter}"] [data-job-id]`).filter({ hasText: POST }).first()
  await expect(moved).toBeVisible()
  await moved.click({ button: 'right' })
  const menu = owner.getByRole('menu', { name: 'Post actions' })
  await expect(menu).toBeVisible()
  await menu.getByRole('menuitem', { name: 'Open post' }).click()
  await expect(owner).toHaveURL(/\/publish-jobs\/[0-9a-f-]+$/)
  const dateLabel = new Intl.DateTimeFormat('en-US', { month: 'short', day: 'numeric', timeZone: 'UTC' }).format(
    new Date(`${dayAfter}T00:00:00Z`),
  )
  const due = owner.locator('dl')
  await expect(due).toContainText(`${dateLabel}, ${dayAfter.slice(0, 4)}`)
  await expect(due).toContainText('10:00 AM')
})

const WEEK_DRAG_ITEMS: FixedItem[] = [
  {
    kind: 'job',
    job_id: WEEK_DOWN_JOB,
    post_id: '018f0000-0000-7000-8000-000000000014',
    scheduled_at: '2026-12-21T10:00:00Z',
    status: 'scheduled',
    campaign_id: null,
    campaign_color: null,
    text_head: 'Ten o’clock',
    account_ids: ['018f0000-0000-7000-8000-0000000000a1'],
    etag: '"v1"',
  },
  {
    kind: 'job',
    job_id: WEEK_SIDEWAYS_JOB,
    post_id: '018f0000-0000-7000-8000-000000000015',
    scheduled_at: '2026-12-22T10:07:00Z',
    status: 'scheduled',
    campaign_id: null,
    campaign_color: null,
    text_head: 'Seven minutes past',
    account_ids: ['018f0000-0000-7000-8000-0000000000a1'],
    etag: '"v1"',
  },
]

for (const dir of ['ltr', 'rtl'] as const) {
  test(`in Week a drag moves by 15 minutes and sideways keeps the minutes (${dir})`, async ({ browser }) => {
    test.setTimeout(120_000)
    const owner = await signedIn(browser, OWNER, ownerPassword())
    await fixedDecember(owner, { items: WEEK_DRAG_ITEMS })
    const moves = await captureMoves(owner)

    await openCalendar(owner, 'week')
    await setDirection(owner, dir, 'week')
    const downBlock = owner.locator(`[role="cell"][data-date="2026-12-21"] [data-job-id="${WEEK_DOWN_JOB}"]`)
    await expect(downBlock).toBeAttached()
    const from = await centerOf(downBlock)
    const column = await owner.locator('[role="cell"][data-date="2026-12-21"]').boundingBox()
    if (!column) throw new Error('week column was not laid out')
    const slotHeight = column.height / 96
    await mouseDrag(owner, from, { x: from.x, y: from.y + slotHeight })
    await expect.poll(() => moves.length).toBe(1)
    expect(moves[0]).toEqual({
      id: WEEK_DOWN_JOB,
      body: { at: { local: '2026-12-21T10:15:00', zone: 'UTC' } },
      ifMatch: '"v1"',
    })
    await expect(owner.getByText(moveLabel('2026-12-21', '10:15'))).toBeVisible()

    moves.length = 0
    await openCalendar(owner, 'week')
    await setDirection(owner, dir, 'week')
    const sidewaysBlock = owner.locator(`[role="cell"][data-date="2026-12-22"] [data-job-id="${WEEK_SIDEWAYS_JOB}"]`)
    await expect(sidewaysBlock).toBeAttached()
    const sidewaysFrom = await centerOf(sidewaysBlock)
    const nextColumn = await owner.locator('[role="cell"][data-date="2026-12-23"]').boundingBox()
    if (!nextColumn) throw new Error('next week column was not laid out')
    await mouseDrag(owner, sidewaysFrom, { x: nextColumn.x + nextColumn.width / 2, y: sidewaysFrom.y })
    await expect.poll(() => moves.length).toBe(1)
    expect(moves[0]).toEqual({
      id: WEEK_SIDEWAYS_JOB,
      body: { at: { local: '2026-12-23T10:07:00', zone: 'UTC' } },
      ifMatch: '"v1"',
    })
    await expect(owner.getByText(moveLabel('2026-12-23', '10:07'))).toBeVisible()
  })
}

for (const dir of ['ltr', 'rtl'] as const) {
  test(`a post can be dropped on the last column (${dir})`, async ({ browser }) => {
    const owner = await signedIn(browser, OWNER, ownerPassword())
    await fixedDecember(owner)
    const moves = await captureMoves(owner)
    await openCalendar(owner, 'month')
    await setDirection(owner, dir, 'month')
    const block = owner.locator(`[role="cell"][data-date="2026-12-25"] [data-job-id="${FRIDAY_JOB}"]`)
    await expect(block).toBeVisible()
    await dragBlockToDay(owner, block, '2026-12-26')
    await expect.poll(() => moves.length).toBe(1)
    expect(moves[0]).toEqual({
      id: FRIDAY_JOB,
      body: { at: { local: '2026-12-26T10:00:00', zone: 'UTC' } },
      ifMatch: '"v1"',
    })
    await expect(owner.getByText('Moved to Dec 26, 2026, 10:00 AM.')).toBeVisible()
  })
}

function roundBox(box: Box): Box {
  return {
    x: Math.round(box.x * 10) / 10,
    y: Math.round(box.y * 10) / 10,
    width: Math.round(box.width * 10) / 10,
    height: Math.round(box.height * 10) / 10,
  }
}

async function toolbarBoxes(page: Page, view: CalendarView): Promise<Box[]> {
  const toolbar = page.getByTestId('calendar').locator('.postit-calendar-toolbar')
  const controls = [
    toolbar.getByRole('button', { name: 'Today', exact: true }),
    toolbar.getByRole('combobox', { name: 'All campaigns' }),
    toolbar.getByRole('button', { name: `Previous ${PERIOD_NOUN[view]}` }),
    toolbar.getByRole('button', { name: `Next ${PERIOD_NOUN[view]}` }),
    ...(['month', 'week', 'workweek', 'agenda'] as const).map((v) =>
      toolbar.getByRole('button', { name: VIEW_LABEL[v], exact: true }),
    ),
  ]
  const boxes: Box[] = []
  for (const control of controls) {
    const box = await control.boundingBox()
    if (!box) throw new Error('a toolbar control was not laid out')
    boxes.push(roundBox(box))
  }
  return boxes
}

test('buttons stay put through 12 next clicks in each view at every width', async ({ browser }) => {
  test.setTimeout(180_000)
  const owner = await signedIn(browser, OWNER, ownerPassword())
  await fixedDecember(owner)
  for (const width of [1440, 1000, 390]) {
    await owner.setViewportSize({ width, height: 900 })
    for (const view of ['month', 'week', 'workweek', 'agenda'] as const) {
      await openCalendar(owner, view)
      const title = owner.getByTestId('calendar').getByRole('heading', { level: 2 })
      const next = owner.getByRole('button', { name: `Next ${PERIOD_NOUN[view]}`, exact: true })
      const initial = await toolbarBoxes(owner, view)
      let previous = (await title.textContent()) ?? ''
      for (let step = 0; step < 12; step++) {
        await next.click()
        await expect(title).not.toHaveText(previous)
        previous = (await title.textContent()) ?? ''
        expect(await toolbarBoxes(owner, view)).toEqual(initial)
      }
    }
  }
})

for (const dir of ['ltr', 'rtl'] as const) {
  test(`at 390 px the grid scrolls sideways, keeps today in view, and fits every button (${dir})`, async ({
    browser,
  }) => {
    test.setTimeout(120_000)
    const owner = await signedIn(browser, OWNER, ownerPassword())
    await owner.setViewportSize({ width: 390, height: 844 })
    // A Thursday-first week puts today (Sunday, Dec 20) in the middle column, so centering really scrolls.
    await fixedDecember(owner, { weekStartsOn: 'thursday' })
    for (const view of ['month', 'week', 'workweek'] as const) {
      await openCalendar(owner, view)
      await setDirection(owner, dir, view)
      const frame = owner.locator('.postit-calendar-frame')
      const sizes = await frame.evaluate((el) => {
        const node = el as unknown as {
          scrollWidth: number
          clientWidth: number
          ownerDocument: { documentElement: { scrollWidth: number; clientWidth: number } }
        }
        return {
          frameWidth: node.scrollWidth,
          frameShown: node.clientWidth,
          pageWidth: node.ownerDocument.documentElement.scrollWidth,
          pageShown: node.ownerDocument.documentElement.clientWidth,
        }
      })
      expect(sizes.frameWidth, `${view} frame`).toBeGreaterThan(sizes.frameShown)
      expect(sizes.pageWidth, `${view} page`).toBeLessThanOrEqual(sizes.pageShown)

      const today = frame.locator('[role="cell"][data-date="2026-12-20"]').first()
      await expect(today).toBeAttached()
      await expect
        .poll(async () => {
          const cell = await today.boundingBox()
          const box = await frame.boundingBox()
          if (!cell || !box) return false
          return cell.x >= box.x - 1 && cell.x + cell.width <= box.x + box.width + 1
        })
        .toBe(true)
      await expect
        .poll(async () => {
          const cell = await today.boundingBox()
          const box = await frame.boundingBox()
          if (!cell || !box) return Number.POSITIVE_INFINITY
          return Math.abs(cell.x + cell.width / 2 - (box.x + box.width / 2))
        })
        .toBeLessThanOrEqual(4)

      for (const v of ['month', 'week', 'workweek', 'agenda'] as const) {
        const button = owner.getByRole('button', { name: VIEW_LABEL[v], exact: true })
        const box = await button.boundingBox()
        expect(box, `${v} button`).not.toBeNull()
        if (box) {
          expect(box.x, `${v} left`).toBeGreaterThanOrEqual(-0.5)
          expect(box.x + box.width, `${v} right`).toBeLessThanOrEqual(390.5)
        }
      }
    }
  })
}

for (const dir of ['ltr', 'rtl'] as const) {
  test(`a post held at the frame edge scrolls the grid and drops under the pointer (${dir})`, async ({ browser }) => {
    test.setTimeout(120_000)
    const owner = await signedIn(browser, OWNER, ownerPassword())
    await owner.setViewportSize({ width: 390, height: 844 })
    await fixedDecember(owner)
    const moves = await captureMoves(owner)
    await openCalendar(owner, 'month')
    await setDirection(owner, dir, 'month')
    const frame = owner.locator('.postit-calendar-frame')
    const frameBox = await frame.boundingBox()
    if (!frameBox) throw new Error('calendar frame was not laid out')
    const block = owner
      .locator('[role="cell"][data-date="2026-12-21"] [data-job-id]')
      .filter({ hasText: 'Winter menu launch' })
      .first()
    await expect(block).toBeVisible()
    const blockBox = await block.boundingBox()
    if (!blockBox) throw new Error('calendar block was not laid out')
    const from = { x: blockBox.x + blockBox.width / 2, y: blockBox.y + blockBox.height / 2 }
    const edgeX = dir === 'ltr' ? frameBox.x + frameBox.width - 8 : frameBox.x + 8
    const before = await frameScrollLeft(frame)
    await owner.mouse.move(from.x, from.y)
    await owner.mouse.down()
    await owner.waitForTimeout(80)
    for (let i = 1; i <= 10; i++) {
      await owner.mouse.move(from.x + ((edgeX - from.x) * i) / 10, from.y)
      await owner.waitForTimeout(20)
    }
    const during = await waitForScrollToSettle(owner, frame)
    expect(Math.abs(during - before)).toBeGreaterThan(20)
    const targetDay = await cellUnderPoint(owner, { x: edgeX, y: from.y })
    expect(targetDay).not.toBeNull()
    await owner.mouse.up()
    await expect.poll(() => moves.length).toBe(1)
    expect(moves[0]?.body).toEqual({ at: { local: `${targetDay ?? ''}T09:00:00`, zone: 'UTC' } })
    await expect(owner.getByText(/^Moved to /)).toBeVisible()
  })
}

for (const dir of ['ltr', 'rtl'] as const) {
  test(`a sideways touch swipe on a post or an empty slot scrolls without acting (${dir})`, async ({ browser }) => {
    test.setTimeout(120_000)
    const { context, page } = await signedInTouch(browser)
    try {
      await fixedDecember(page)
      const moves = await captureMoves(page)
      await openCalendar(page, 'month')
      await setDirection(page, dir, 'month')
      const frame = page.locator('.postit-calendar-frame')
      const cdp = (await context.newCDPSession(page)) as CdpSession
      const url = page.url()
      const swipeDelta = dir === 'ltr' ? -120 : 120

      const block = page.locator('[role="cell"][data-date="2026-12-21"] [data-job-id]').first()
      await expect(block).toBeVisible()
      const blockBox = await block.boundingBox()
      if (!blockBox) throw new Error('touch post block was not laid out')
      await frame.evaluate((el) => {
        ;(el as unknown as { scrollLeft: number }).scrollLeft = 0
      })
      await page.waitForTimeout(120)
      const startBlock = await frameScrollLeft(frame)
      await swipe(
        page,
        cdp,
        { x: blockBox.x + blockBox.width / 2, y: blockBox.y + blockBox.height / 2 },
        { x: blockBox.x + blockBox.width / 2 + swipeDelta, y: blockBox.y + blockBox.height / 2 },
      )
      const afterBlock = await frameScrollLeft(frame)
      expect(Math.abs(afterBlock - startBlock)).toBeGreaterThan(20)
      expect(moves).toEqual([])
      expect(page.url()).toBe(url)
      await expect(page.getByRole('dialog')).toHaveCount(0)
      await expect(page.getByRole('menu')).toHaveCount(0)
      await expect(block).toBeVisible()

      const empty = page.locator('[role="cell"][data-date="2026-12-01"]').first()
      await expect(empty).toBeAttached()
      const emptyBox = await empty.boundingBox()
      if (!emptyBox) throw new Error('touch empty cell was not laid out')
      await frame.evaluate((el) => {
        ;(el as unknown as { scrollLeft: number }).scrollLeft = 0
      })
      await page.waitForTimeout(120)
      const startEmpty = await frameScrollLeft(frame)
      const emptyFrom = { x: emptyBox.x + emptyBox.width / 2, y: emptyBox.y + emptyBox.height - 15 }
      await swipe(page, cdp, emptyFrom, { x: emptyFrom.x + swipeDelta, y: emptyFrom.y })
      const afterEmpty = await frameScrollLeft(frame)
      expect(Math.abs(afterEmpty - startEmpty)).toBeGreaterThan(20)
      expect(moves).toEqual([])
      expect(page.url()).toBe(url)
      await expect(page.getByRole('dialog')).toHaveCount(0)
      await expect(page.getByRole('menu')).toHaveCount(0)
    } finally {
      await context.close()
    }
  })
}

test('a phone on its side keeps the grid at least 24rem high and scrolls the page to its end', async ({ browser }) => {
  const owner = await signedIn(browser, OWNER, ownerPassword())
  await owner.setViewportSize({ width: 844, height: 390 })
  await fixedDecember(owner)
  await openCalendar(owner, 'month')
  const frame = await owner.locator('.postit-calendar-frame').boundingBox()
  expect(frame).not.toBeNull()
  expect(frame?.height ?? 0).toBeGreaterThanOrEqual(384 - 0.5)
  const scrolled = await owner.getByTestId('calendar').evaluate((el) => {
    const dom = globalThis as unknown as { getComputedStyle(node: unknown): { overflowY: string } }
    let node = el as unknown as ScrollNode | null
    while (node) {
      if (node.scrollHeight > node.clientHeight + 1 && dom.getComputedStyle(node).overflowY === 'auto') {
        node.scrollTop = node.scrollHeight
        return { top: node.scrollTop, client: node.clientHeight, total: node.scrollHeight }
      }
      node = node.parentElement
    }
    return null
  })
  expect(scrolled).not.toBeNull()
  if (scrolled) {
    expect(scrolled.total).toBeGreaterThan(scrolled.client)
    expect(scrolled.top).toBeGreaterThan(0)
    expect(scrolled.top + scrolled.client).toBeGreaterThanOrEqual(scrolled.total - 1)
  }
})

test('a click on an empty slot opens the composer with the slot time in the publish dialog', async ({ browser }) => {
  const owner = await signedIn(browser, OWNER, ownerPassword())
  await fixedDecember(owner)
  await owner.route('**/api/v1/posts/*/validate', (route) =>
    route.fulfill({ json: { valid: true, targets: [], violations: [] } }),
  )
  await owner.route('**/api/v1/posts', (route) => {
    if (route.request().method() !== 'POST') return route.fallback()
    return route.fulfill({
      status: 201,
      headers: { ETag: '"v1"' },
      json: {
        id: '018f0000-0000-7000-8000-0000000000b1',
        kind: 'post',
        text: 'Slot start',
        link: null,
        tags: [],
        disclose_ai_generated: false,
        campaign_id: null,
        status: 'draft',
        version: 1,
        has_live_history: false,
        created_at: '2026-11-01T10:00:00Z',
        updated_at: '2026-11-01T10:00:00Z',
        media: [],
        targets: ['018f0000-0000-7000-8000-0000000000a1'],
        overrides: [],
        last_published: [],
      },
    })
  })
  await openCalendar(owner, 'month')
  const cell = owner.locator('[role="cell"][data-date="2026-12-23"]').first()
  await expect(cell).toBeVisible()
  const box = await cell.boundingBox()
  if (!box) throw new Error('empty cell was not laid out')
  await owner.mouse.click(box.x + box.width / 2, box.y + box.height - 15)
  await expect(owner).toHaveURL(/\/compose\/new\?at=2026-12-23T09:00$/)
  await expect(owner.getByRole('heading', { name: 'New post' })).toBeVisible()
  await owner.getByRole('checkbox', { name: 'Shop' }).check()
  await owner.getByLabel('What do you want to say?').fill('Slot start')
  await owner.getByRole('button', { name: 'Save and publish' }).click()
  const dialog = owner.getByRole('dialog', { name: 'Publish this post' })
  await expect(dialog).toBeVisible()
  await expect(dialog.getByRole('radio', { name: 'Later' })).toBeChecked()
  await expect(dialog.getByLabel('Date')).toHaveValue('2026-12-23')
  await expect(dialog.getByLabel('Time', { exact: true })).toHaveValue('09:00')
})

test('two minute ticks do not move a week scrolled by hand', async ({ browser }) => {
  const owner = await signedIn(browser, OWNER, ownerPassword())
  await fixedDecember(owner, { clock: 'install' })
  let requests = 0
  owner.on('request', (request) => {
    if (request.url().includes('/api/v1/calendar?')) requests += 1
  })
  await openCalendar(owner, 'week')
  const frame = owner.locator('.postit-calendar-frame')
  await expect.poll(() => requests).toBeGreaterThan(0)
  await expect(owner.locator('[role="cell"][data-date="2026-12-20"]').first()).toBeAttached()
  const box = await frame.boundingBox()
  if (!box) throw new Error('calendar frame was not laid out')
  const start = await weekScroller(frame)
  expect(start).not.toBeNull()
  await owner.mouse.move(box.x + box.width / 2, box.y + box.height / 2)
  await owner.mouse.wheel(0, 500)
  await owner.waitForTimeout(400)
  const scrolled = await weekScroller(frame)
  expect(scrolled).not.toBeNull()
  expect((scrolled?.scrollTop ?? 0) - (start?.scrollTop ?? 0)).toBeGreaterThan(50)

  const first = requests
  await owner.clock.runFor(60_000)
  await expect.poll(() => requests).toBeGreaterThan(first)
  const second = requests
  await owner.clock.runFor(60_000)
  await expect.poll(() => requests).toBeGreaterThan(second)
  await owner.waitForTimeout(300)
  const after = await weekScroller(frame)
  expect(after?.scrollTop).toBe(scrolled?.scrollTop)
})

test('the calendar screenshots of Month and Week in both themes and directions', async ({ browser }) => {
  test.setTimeout(180_000)
  const owner = await signedIn(browser, OWNER, ownerPassword())
  await fixedDecember(owner)
  await owner.emulateMedia({ colorScheme: 'light' })
  for (const dir of ['ltr', 'rtl'] as const) {
    await openCalendar(owner, 'month')
    await setDirection(owner, dir, 'month')
    await expect(owner.locator(`[role="cell"][data-date="2026-12-21"] [data-job-id]`)).toBeVisible()
    await settleForScreenshot(owner)
    await expect(owner.getByTestId('calendar')).toHaveScreenshot(`calendar-month-light-${dir}.png`)

    await openCalendar(owner, 'week')
    await setDirection(owner, dir, 'week')
    await expect(owner.locator(`[role="cell"][data-date="2026-12-21"] [data-job-id]`)).toBeAttached()
    await scrollWeekToHour(owner.locator('.postit-calendar-frame'), 8.5)
    await owner.waitForTimeout(200)
    await settleForScreenshot(owner)
    await expect(owner.getByTestId('calendar')).toHaveScreenshot(`calendar-week-light-${dir}.png`)
  }
  for (const dir of ['ltr', 'rtl'] as const) {
    await openCalendar(owner, 'month')
    await setDirection(owner, dir, 'month')
    await owner.evaluate(() => {
      const doc = globalThis as unknown as { document: { documentElement: { classList: { add(name: string): void } } } }
      doc.document.documentElement.classList.add('dark')
    })
    await expect(owner.locator(`[role="cell"][data-date="2026-12-21"] [data-job-id]`)).toBeVisible()
    await settleForScreenshot(owner)
    await expect(owner.getByTestId('calendar')).toHaveScreenshot(`calendar-month-dark-${dir}.png`)
  }
})
