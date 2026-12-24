import { expect, test } from '@playwright/test'
import { composePost, connectMock, literal, offerPlatforms, OWNER, ownerPassword, signedIn } from './support.ts'

test.skip(!process.env.POSTIT_E2E, 'opt-in: needs the dev stack (cargo dev, for the mock platforms) and Zitadel')

// The D5 slice end to end: schedule a mock post for tomorrow, see it on the calendar, drag it a day with the mouse,
// and see the job page name the new day. Then the fixed-data month screenshots in both directions.
test.describe.configure({ mode: 'serial' })

const RUN = Date.now().toString(36)
const ACCOUNT = `e2e-cal-${RUN}`
const POST = `Calendar drag check, e2e run ${RUN}`

function addDays(ymd: string, n: number): string {
  return new Date(Date.parse(`${ymd}T00:00:00Z`) + n * 86_400_000).toISOString().slice(0, 10)
}

/** Takes the browser's zone as the saved preference, so the dialog, the calendar, and the test agree. */
async function useBrowserZone(page: import('@playwright/test').Page) {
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

test('a scheduled post can be dragged to the next day from the calendar', async ({ browser }) => {
  test.setTimeout(120_000)
  const owner = await signedIn(browser, OWNER, ownerPassword())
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

  await owner.goto(`/calendar?date=${tomorrow}`)
  const item = owner.locator(`[data-day="${tomorrow}"]`).getByRole('link', { name: literal(POST) })
  await expect(item).toBeVisible()
  const handle = item.locator('xpath=ancestor::*[@data-calendar-item][1]').getByRole('button', { name: /^Drag / })
  const from = await handle.boundingBox()
  const target = await owner.locator(`[data-day="${dayAfter}"]`).boundingBox()
  if (!from || !target) throw new Error('calendar cells were not laid out')
  await owner.mouse.move(from.x + from.width / 2, from.y + from.height / 2)
  await owner.mouse.down()
  await owner.mouse.move(target.x + target.width / 2, target.y + target.height / 2, { steps: 10 })
  await owner.mouse.up()

  await expect(owner.getByText(/^Moved to /)).toBeVisible()
  const moved = owner.locator(`[data-day="${dayAfter}"]`).getByRole('link', { name: literal(POST) })
  await expect(moved).toBeVisible()
  await moved.click()
  await expect(owner).toHaveURL(/\/publish-jobs\/[0-9a-f-]+$/)
  const dateLabel = new Intl.DateTimeFormat('en-US', { month: 'short', day: 'numeric', timeZone: 'UTC' }).format(
    new Date(`${dayAfter}T00:00:00Z`),
  )
  const due = owner.locator('dl')
  await expect(due).toContainText(`${dateLabel}, ${dayAfter.slice(0, 4)}`)
  await expect(due).toContainText('10:00 AM')
})

test('the month view matches its screenshots in both directions', async ({ browser }) => {
  const owner = await signedIn(browser, OWNER, ownerPassword())
  await owner.clock.setFixedTime(new Date('2026-12-20T03:00:00Z'))
  await owner.route('**/api/v1/me/preferences', (route) =>
    route.fulfill({
      json: {
        locale: 'en-US',
        timezone: 'UTC',
        email_notifications: true,
        comment_digest: false,
        store_ai_prompts: false,
        checklist_dismissed: false,
        setup_completed_at: '2026-11-01T10:00:00Z',
        switches: [],
      },
    }),
  )
  await owner.route('**/api/v1/calendar*', (route) =>
    route.fulfill({
      json: {
        items: [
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
        ],
      },
    }),
  )
  await owner.route('**/api/v1/accounts*', (route) =>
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
  await owner.route('**/api/v1/platforms', (route) =>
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
  await owner.route('**/api/v1/platforms/*/icon', (route) => route.fulfill({ status: 404 }))
  await owner.route('**/api/v1/campaigns*', (route) =>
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
  await owner.goto('/calendar?view=month&date=2026-12-20')
  const calendar = owner.getByTestId('calendar')
  await expect(calendar.getByRole('link', { name: /Winter menu launch/ })).toBeVisible()
  // The badges, handle, and menu must leave the text room to be read.
  const text = await calendar.getByText('Winter menu launch').boundingBox()
  expect(text?.width ?? 0).toBeGreaterThan(60)
  for (const dir of ['ltr', 'rtl'] as const) {
    await owner.locator('html').evaluate((el, d) => {
      // The node tsconfig omits the DOM lib; Playwright passes the real <html> element.
      // eslint-disable-next-line @typescript-eslint/no-unsafe-call, @typescript-eslint/no-unsafe-member-access
      el.setAttribute('dir', d)
    }, dir)
    await expect(calendar).toHaveScreenshot(`calendar-month-${dir}.png`)
  }
})
