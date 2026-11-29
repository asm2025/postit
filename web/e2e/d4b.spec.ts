import { deflateSync } from 'node:zlib'
import { expect, test, type Browser, type Page } from '@playwright/test'
import { STACK } from '../playwright.config.ts'
import { login } from './support.ts'

test.skip(!process.env.POSTIT_E2E, 'opt-in: needs the dev stack (cargo dev, for the mock platforms) and Zitadel')

// The D4b slice end to end, in the order a person meets it: media, brand and campaign, a composed post, a dry run,
// a scheduled live publish that goes out, and the same by a delegate. The steps share the dev stack's state, so
// they run in order.
test.describe.configure({ mode: 'serial' })

const OWNER = 'admin@postit.com'
const DELEGATE = 'member@postit.com'
const ACCOUNT = 'e2e-pub'
// A per-run suffix keeps the names unique, so the spec can run again on the same database.
const RUN = Date.now().toString(36)
const CAMPAIGN = `e2e spring ${RUN}`
const POST = `Fresh loaves at eight, e2e run ${RUN}`
const PICTURE = `e2e-picture-${RUN}.png`

const ownerPassword = () => process.env.POSTIT_ADMIN_PASSWORD ?? ''
const delegatePassword = () => process.env.POSTIT_MEMBER_PASSWORD ?? ''

async function signedIn(browser: Browser, email: string, password: string) {
  const page = await (await browser.newContext(STACK)).newPage()
  await login(page, email, password)
  await expect(page.getByRole('navigation', { name: 'Main' })).toBeVisible()
  return page
}

/** A valid PNG of random pixels, about 1 MB: it does not compress, so the upload really takes several chunks. */
function png(width: number, height: number): Buffer {
  const crcTable = Array.from({ length: 256 }, (_, n) => {
    let c = n
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1
    return c >>> 0
  })
  const crc = (buf: Buffer) => {
    let c = 0xffffffff
    for (const b of buf) c = crcTable[(c ^ b) & 0xff] ^ (c >>> 8)
    return (c ^ 0xffffffff) >>> 0
  }
  const chunk = (type: string, data: Buffer) => {
    const body = Buffer.concat([Buffer.from(type, 'ascii'), data])
    const out = Buffer.alloc(body.length + 8)
    out.writeUInt32BE(data.length, 0)
    body.copy(out, 4)
    out.writeUInt32BE(crc(body), body.length + 4)
    return out
  }
  const header = Buffer.alloc(13)
  header.writeUInt32BE(width, 0)
  header.writeUInt32BE(height, 4)
  header[8] = 8 // bit depth
  header[9] = 2 // RGB
  const row = width * 3 + 1
  const raw = Buffer.alloc(row * height)
  for (let y = 0; y < height; y++) {
    for (let x = 1; x < row; x++) raw[y * row + x] = Math.floor(Math.random() * 256)
  }
  return Buffer.concat([
    Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]),
    chunk('IHDR', header),
    chunk('IDAT', deflateSync(raw, { level: 0 })),
    chunk('IEND', Buffer.alloc(0)),
  ])
}

async function connectMock(page: Page, name: string) {
  await page.goto('/accounts/connect/mock')
  await page.getByLabel(/account name/i).fill(name)
  await page.getByLabel(/token/i).fill(`token-${name}`)
  await page.getByRole('button', { name: 'Check credentials' }).click()
  await expect(page.getByRole('heading', { name: 'Choose the accounts to connect' })).toBeVisible()
  await page.getByRole('button', { name: 'Confirm' }).click()
  await expect(page).toHaveURL(/\/accounts$/)
}

/** Writes a post to the account, with `text`, and saves it. */
async function compose(page: Page, text: string) {
  await page.goto('/compose/new')
  await page.getByLabel('What do you want to say?').fill(text)
  await page.getByRole('checkbox', { name: ACCOUNT }).check()
  await page.getByRole('button', { name: 'Save draft' }).click()
  await expect(page.getByText('All changes saved.')).toBeVisible()
  await expect(page).toHaveURL(/\/compose\/[0-9a-f-]+$/)
}

test('the owner uploads a picture and sees its thumbnail', async ({ browser }) => {
  const owner = await signedIn(browser, OWNER, ownerPassword())
  await owner.goto('/admin/platforms')
  // Only the credential mock: this spec never connects through OAuth, and dev builds register no Mock OAuth.
  for (const name of ['Mock']) {
    const toggle = owner.getByRole('switch', { name: `Offer ${name} to people` })
    if ((await toggle.getAttribute('aria-checked')) !== 'true') await toggle.click()
  }
  await connectMock(owner, ACCOUNT)

  await owner.goto('/media')
  await owner
    .locator('input[type=file]')
    .first()
    .setInputFiles({
      name: PICTURE,
      mimeType: 'image/png',
      buffer: png(600, 600),
    })
  await expect(owner.getByRole('button', { name: PICTURE })).toBeVisible({ timeout: 60_000 })
  await expect(owner.locator('img[src*="thumbnail"], img[src*="thumb"]').first()).toBeVisible()
})

test('the owner writes a brand profile and makes a campaign', async ({ browser }) => {
  const owner = await signedIn(browser, OWNER, ownerPassword())

  await owner.goto('/brand')
  await owner.getByLabel('What your business does').fill('We bake bread for the neighborhood.')
  await owner.getByLabel('Who you write for').fill('People who live nearby.')
  await owner.getByRole('button', { name: 'Save' }).click()
  await expect(owner.getByText('Saved.')).toBeVisible()

  await owner.goto('/campaigns')
  await owner.getByRole('button', { name: 'New campaign' }).click()
  const dialog = owner.getByRole('dialog')
  await dialog.getByLabel('Name').fill(CAMPAIGN)
  await dialog.getByRole('radio', { name: 'Violet' }).click()
  await dialog.getByRole('button', { name: 'Save' }).click()
  await expect(owner.getByRole('table', { name: 'Campaigns' }).getByText(CAMPAIGN)).toBeVisible()
})

test('the owner composes, checks, and saves a post with the picture and the campaign', async ({ browser }) => {
  const owner = await signedIn(browser, OWNER, ownerPassword())
  await owner.goto('/compose/new')
  await owner.getByLabel('What do you want to say?').fill(POST)
  await owner.getByRole('checkbox', { name: ACCOUNT }).check()
  await owner.getByRole('button', { name: 'Add files' }).click()
  await owner.getByRole('dialog').getByRole('button', { name: PICTURE }).first().click()
  await owner
    .getByRole('dialog')
    .getByRole('button', { name: /Use 1 file/ })
    .click()
  await owner.getByRole('combobox', { name: 'Campaign' }).click()
  await owner.getByRole('option', { name: CAMPAIGN }).click()

  await owner.getByRole('button', { name: 'Check', exact: true }).click()
  await expect(owner.getByText('No problems found.')).toBeVisible()
  await owner.getByRole('button', { name: 'Save draft' }).click()
  await expect(owner.getByText('All changes saved.')).toBeVisible()
  await expect(owner).toHaveURL(/\/compose\/[0-9a-f-]+$/)
})

test('a dry run ends published with simulated deliveries', async ({ browser }) => {
  const owner = await signedIn(browser, OWNER, ownerPassword())
  await owner.goto('/compose')
  await owner
    .getByRole('link', { name: POST })
    .first()
    .click()

  await owner.getByRole('button', { name: 'Publish', exact: true }).click()
  const dialog = owner.getByRole('dialog', { name: 'Publish this post' })
  await dialog.getByRole('switch', { name: 'Test run: nothing is posted' }).click()
  await dialog.getByRole('button', { name: 'Run a test' }).click()
  await expect(owner.getByText('Test run started.')).toBeVisible()

  await owner.getByRole('link', { name: 'See the job' }).click()
  await expect(owner.getByText('Test run done')).toBeVisible({ timeout: 60_000 })
})

test('a live publish scheduled two minutes ahead shows in the queue and ends published with a link', async ({
  browser,
}) => {
  // Two minutes of waiting for the worker, then up to four for history: past the default 30 s.
  test.setTimeout(7 * 60_000)
  const owner = await signedIn(browser, OWNER, ownerPassword())
  const zone = await owner.evaluate(() => Intl.DateTimeFormat().resolvedOptions().timeZone)
  const ahead = new Date(Date.now() + 2 * 60_000).toLocaleString('sv-SE', { timeZone: zone }) // YYYY-MM-DD HH:MM:SS

  await owner.goto('/compose')
  await owner
    .getByRole('link', { name: POST })
    .first()
    .click()
  await owner.getByRole('button', { name: 'Publish', exact: true }).click()
  const dialog = owner.getByRole('dialog', { name: 'Publish this post' })
  await dialog.getByRole('radio', { name: 'Later' }).click()
  // A saved zone that is not this browser's gets asked about once: take the browser's.
  const ask = dialog.getByRole('group', { name: 'Time zone question' })
  if (await ask.isVisible()) await ask.getByRole('button', { name: /^Use / }).click()
  await dialog.getByLabel('Date').fill(ahead.slice(0, 10))
  // Exact: "Time zone" also matches a plain 'Time' label.
  await dialog.getByLabel('Time', { exact: true }).fill(ahead.slice(11, 16))
  await dialog.getByRole('checkbox', { name: /publishes for real/ }).check()
  await dialog.getByRole('button', { name: 'Schedule it' }).click()
  await expect(owner.getByText(/Scheduled for/)).toBeVisible()

  await owner.goto('/queue')
  await expect(owner.getByRole('link', { name: POST }).first()).toBeVisible()

  // The worker publishes it when the time comes; history shows it with its link on the platform.
  // Test runs are filtered out: the dry run above is already in history under the same text.
  const published = owner.getByRole('link', { name: POST }).first()
  await expect(async () => {
    await owner.goto('/history?tests=none')
    await expect(published).toBeVisible({ timeout: 5_000 })
  }).toPass({ timeout: 4 * 60_000, intervals: [10_000] })
  await published.click()
  await expect(owner.getByRole('link', { name: 'See it on the platform' })).toBeVisible()
})

test('a delegate with publish composes, dry-runs, and publishes live with the confirmation tick', async ({
  browser,
}) => {
  const owner = await signedIn(browser, OWNER, ownerPassword())
  await owner.goto('/delegations')
  await owner.getByRole('button', { name: 'Give access' }).click()
  const grant = owner.getByRole('dialog')
  await grant.getByLabel('Their email').fill(DELEGATE)
  await expect(grant.getByText(/Found:/)).toBeVisible()
  await grant.getByRole('combobox', { name: 'Access level' }).click()
  await owner.getByRole('option', { name: 'Publish' }).click()
  await grant.getByRole('button', { name: 'Give access' }).click()

  const delegate = await signedIn(browser, DELEGATE, delegatePassword())
  await delegate.getByRole('combobox', { name: 'Workspace' }).click()
  await delegate
    .getByRole('option', { name: /workspace · Can publish/ })
    .first()
    .click()
  await compose(delegate, 'A delegate wrote this, e2e run')

  await delegate.getByRole('button', { name: 'Publish', exact: true }).click()
  let dialog = delegate.getByRole('dialog', { name: 'Publish this post' })
  await dialog.getByRole('switch', { name: 'Test run: nothing is posted' }).click()
  await dialog.getByRole('button', { name: 'Run a test' }).click()
  await expect(delegate.getByText('Test run started.')).toBeVisible()

  await delegate.getByRole('button', { name: 'Publish', exact: true }).click()
  dialog = delegate.getByRole('dialog', { name: 'Publish this post' })
  const go = dialog.getByRole('button', { name: 'Publish now' })
  await expect(go).toBeDisabled() // the tick comes first
  await dialog.getByRole('checkbox', { name: /publishes for real/ }).check()
  await go.click()
  await expect(delegate.getByText('Publishing now.')).toBeVisible()
})
