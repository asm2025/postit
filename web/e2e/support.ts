import { deflateSync } from 'node:zlib'
import { expect, test, type Browser, type BrowserContext, type Locator, type Page } from '@playwright/test'
import { STACK } from '../playwright.config.ts'

/** The two development users the specs sign in as; their passwords come from the dev stack's vault. */
export const OWNER = 'admin@postit.com'
export const DELEGATE = 'member@postit.com'
export const ownerPassword = () => process.env.POSTIT_ADMIN_PASSWORD ?? ''
export const delegatePassword = () => process.env.POSTIT_MEMBER_PASSWORD ?? ''

/** A string as a regular expression that matches it literally. */
export const literal = (text: string) => new RegExp(text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'))

/** Signs in through the identity provider's own pages; the passwords come from the dev stack's vault. */
export async function login(page: Page, email: string, password: string) {
  await page.goto('/')
  await page.getByRole('button', { name: 'Sign in' }).click()
  // Login V2 hydrates its pages in the browser; filling before that can be cleared, leaving Continue disabled.
  await page.getByLabel(/login name|email/i).waitFor()
  await page.waitForLoadState('networkidle')
  await page.getByLabel(/login name|email/i).fill(email)
  await page.getByRole('button', { name: /^continue$/i }).click()
  // Exact: the page also has a "Show password" toggle, which a /password/i label also matches.
  await page.getByLabel('Password', { exact: true }).fill(password)
  await page.getByRole('button', { name: /^continue$/i }).click()
}

/** The browser contexts `signedIn` opened, with the test that opened each. */
const opened: { testId: string; context: BrowserContext }[] = []

/**
 * A new browser with `email` signed in, ready on the shell. The contexts an earlier test opened are closed first: left
 * open, their pages keep polling as the same user and spend that user's API rate limit under the later tests.
 */
export async function signedIn(browser: Browser, email: string, password: string) {
  const { testId } = test.info()
  for (const old of opened.filter((o) => o.testId !== testId)) {
    opened.splice(opened.indexOf(old), 1)
    await old.context.close()
  }
  const context = await browser.newContext(STACK)
  opened.push({ testId, context })
  const page = await context.newPage()
  await login(page, email, password)
  await expect(page.getByRole('navigation', { name: 'Main' })).toBeVisible()
  return page
}

/**
 * Makes sure `email` is an active user: signs it in once, and if that first sign-in left it waiting for approval,
 * approves it as the admin. A grant by email finds only a user who has signed in, so a delegate on an emptied
 * database needs this first.
 */
export async function ensureApproved(browser: Browser, email: string, password: string) {
  const page = await (await browser.newContext(STACK)).newPage()
  await login(page, email, password)
  const waiting = page.getByRole('heading', { name: 'Waiting for approval' })
  const shell = page.getByRole('navigation', { name: 'Main' })
  await expect(waiting.or(shell)).toBeVisible()
  const pending = await waiting.isVisible()
  await page.context().close()
  if (!pending) return

  const admin = await signedIn(browser, OWNER, ownerPassword())
  await admin.goto('/users')
  await admin.getByRole('searchbox').fill(email)
  const row = admin.getByRole('row').filter({ hasText: email })
  await row.getByRole('button', { name: /^Actions for / }).click()
  await admin.getByRole('menuitem', { name: 'Approve' }).click()
  await expect(row).toContainText(/active/i)
}

/** Switches the named platforms on for everyone, as the admin; one that is already on is left alone. */
export async function offerPlatforms(page: Page, names: string[]) {
  await page.goto('/admin/platforms')
  for (const name of names) {
    const toggle = page.getByRole('switch', { name: `Offer ${name} to people` })
    if ((await toggle.getAttribute('aria-checked')) !== 'true') await toggle.click()
    await expect(toggle).toHaveAttribute('aria-checked', 'true')
  }
}

/**
 * Connects a mock account by its credentials. It ends on `/accounts`, or on `returnsTo` when a flow such as the
 * setup wizard sent the person here and takes them back.
 */
export async function connectMock(page: Page, name: string, returnsTo = /\/accounts$/) {
  await page.goto('/accounts/connect/mock')
  await page.getByLabel(/account name/i).fill(name)
  await page.getByLabel(/token/i).fill(`token-${name}`)
  await page.getByRole('button', { name: 'Check credentials' }).click()
  await expect(page.getByRole('heading', { name: 'Choose the accounts to connect' })).toBeVisible()
  await page.getByRole('button', { name: 'Confirm' }).click()
  await expect(page).toHaveURL(returnsTo)
}

/**
 * Connects an email account that sends through the SMTP tool the dev stack uses (Papercut). `POSTIT_E2E_SMTP_HOST`
 * and `POSTIT_E2E_SMTP_PORT` say where it listens as the server sees it: `host.docker.internal` and 25 for the
 * Docker stack, `localhost` for `cargo dev`.
 */
export async function connectEmail(page: Page, account: { name: string; address: string }) {
  await page.goto('/accounts/connect/email')
  await page.getByLabel(/^From name/).fill(account.name)
  await page.getByLabel(/^From address/).fill(account.address)
  await page.getByLabel(/^Postal address/).fill('1 Baker Street, Springfield 00000')
  await page.getByLabel(/^SMTP host/).fill(process.env.POSTIT_E2E_SMTP_HOST ?? 'host.docker.internal')
  await page.getByLabel(/^Port/).fill(process.env.POSTIT_E2E_SMTP_PORT ?? '25')
  await page.getByRole('combobox', { name: 'Encryption' }).click()
  await page.getByRole('option', { name: 'None (local servers only)' }).click()
  await page.getByRole('button', { name: 'Check credentials' }).click()
  await expect(page.getByRole('heading', { name: 'Choose the accounts to connect' })).toBeVisible()
  await page.getByRole('button', { name: 'Confirm' }).click()
  await expect(page).toHaveURL(/\/accounts$/)
}

/** A valid PNG of random pixels: it does not compress, so a large one really takes several upload chunks. */
export function png(width: number, height: number): Buffer {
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

/** Uploads a picture to the media library and waits until it is listed. */
export async function uploadPicture(page: Page, name: string, size: number) {
  await page.goto('/media')
  await page
    .locator('input[type=file]')
    .first()
    .setInputFiles({ name, mimeType: 'image/png', buffer: png(size, size) })
  await expect(page.getByRole('button', { name })).toBeVisible({ timeout: 60_000 })
}

/** Saves the post in the composer and waits for the saved state. */
export async function saveDraft(page: Page) {
  await page.getByRole('button', { name: 'Save draft' }).click()
  await expect(page.getByText('All changes saved.')).toBeVisible()
  await expect(page).toHaveURL(/\/compose\/[0-9a-f-]+$/)
}

/** Writes a post to the account, with `text`, and saves it. */
export async function composePost(page: Page, account: string, text: string) {
  await page.goto('/compose/new')
  await page.getByLabel('What do you want to say?').fill(text)
  await page.getByRole('checkbox', { name: account }).check()
  await saveDraft(page)
}

/** From a saved post: publishes it for real now, with the confirmation tick. */
export async function publishNow(page: Page) {
  await page.getByRole('button', { name: 'Publish', exact: true }).click()
  const dialog = page.getByRole('dialog', { name: 'Publish this post' })
  await dialog.getByRole('checkbox', { name: /publishes for real/ }).check()
  await dialog.getByRole('button', { name: 'Publish now' }).click()
  await expect(page.getByText('Publishing now.')).toBeVisible()
}

/** From a saved post: schedules a live publish `minutesAhead` minutes from now, in the browser's time zone. */
export async function scheduleLive(page: Page, minutesAhead = 2) {
  const zone = await page.evaluate(() => Intl.DateTimeFormat().resolvedOptions().timeZone)
  const ahead = new Date(Date.now() + minutesAhead * 60_000).toLocaleString('sv-SE', { timeZone: zone }) // YYYY-MM-DD HH:MM:SS
  await page.getByRole('button', { name: 'Publish', exact: true }).click()
  const dialog = page.getByRole('dialog', { name: 'Publish this post' })
  await dialog.getByRole('radio', { name: 'Later' }).click()
  // A saved zone that is not this browser's gets asked about once: take the browser's.
  const ask = dialog.getByRole('group', { name: 'Time zone question' })
  if (await ask.isVisible()) await ask.getByRole('button', { name: /^Use / }).click()
  await dialog.getByLabel('Date').fill(ahead.slice(0, 10))
  // Exact: "Time zone" also matches a plain 'Time' label.
  await dialog.getByLabel('Time', { exact: true }).fill(ahead.slice(11, 16))
  await dialog.getByRole('checkbox', { name: /publishes for real/ }).check()
  await dialog.getByRole('button', { name: 'Schedule it' }).click()
  await expect(page.getByText(/Scheduled for/)).toBeVisible()
}

/**
 * Waits for the worker to publish the post and opens it from the history, where its link on the platform shows.
 * Test runs are filtered out: a dry run of the same post is already in the history under the same text.
 */
export async function openPublishedPost(page: Page, text: string) {
  const published = page.getByRole('link', { name: text }).first()
  await expect(async () => {
    await page.goto('/history?tests=none')
    await expect(published).toBeVisible({ timeout: 5_000 })
  }).toPass({ timeout: 4 * 60_000, intervals: [10_000] })
  await published.click()
  await expect(page.getByRole('link', { name: 'See it on the platform' })).toBeVisible()
}

/** Creates a contact list and waits for it in the table. */
export async function createList(page: Page, name: string) {
  await page.goto('/contacts/lists')
  await page.getByRole('button', { name: 'New list' }).click()
  const dialog = page.getByRole('dialog')
  await dialog.getByLabel('Name').fill(name)
  await dialog.getByRole('button', { name: 'Save' }).click()
  await expect(page.getByRole('link', { name: `Show the members of ${name}` })).toBeVisible()
}

/** Adds a contact and puts it in the list; ends on the contact's page. */
export async function addContact(
  page: Page,
  contact: { email: string; firstName?: string; list: string; unsubscribed?: boolean },
) {
  await page.goto('/contacts')
  await page.getByRole('button', { name: 'Add contact', exact: true }).click()
  const dialog = page.getByRole('dialog')
  await dialog.getByLabel('Email', { exact: true }).fill(contact.email)
  if (contact.firstName) await dialog.getByLabel('First name').fill(contact.firstName)
  await dialog.getByLabel('Where they agreed to hear from you').fill('e2e signup form')
  await dialog.getByRole('button', { name: 'Save' }).click()
  await expect(page).toHaveURL(/\/contacts\/[0-9a-f-]+$/)

  await page.getByRole('combobox', { name: 'Add to a list' }).click()
  await page.getByRole('option', { name: contact.list, exact: true }).click()
  await page.getByRole('button', { name: 'Add', exact: true }).click()
  await expect(page.getByRole('button', { name: `Remove from ${contact.list}` })).toBeVisible()

  if (contact.unsubscribed) {
    await page.getByRole('button', { name: 'Edit', exact: true }).click()
    const edit = page.getByRole('dialog', { name: 'Edit contact' })
    await edit.getByRole('combobox', { name: 'Status' }).click()
    await page.getByRole('option', { name: 'Unsubscribed', exact: true }).click()
    await edit.getByRole('button', { name: 'Save' }).click()
    await expect(edit).toHaveCount(0)
  }
}

/**
 * Starts an email campaign in the composer: the email account as the only target, the list as the audience, the
 * subject, and the first two blocks every new email starts with (a heading and a text). Returns the email editor,
 * so a spec can add blocks of its own; nothing is saved yet.
 */
export async function startCampaign(
  page: Page,
  campaign: { account: string; list: string; subject: string; heading: string; text: string },
): Promise<Locator> {
  await page.goto('/compose/new')
  await page.getByLabel('What do you want to say?').fill(`Campaign: ${campaign.subject}`)
  await page.getByRole('checkbox', { name: campaign.account }).check()
  await page.getByRole('region', { name: 'Audience' }).getByRole('checkbox', { name: campaign.list }).check()
  const editor = page.getByRole('region', { name: 'Email', exact: true })
  await editor.getByLabel('Subject').fill(campaign.subject)
  await editor.getByRole('listitem', { name: 'Block 1: Heading' }).getByLabel('Heading text').fill(campaign.heading)
  await editor.getByRole('listitem', { name: 'Block 2: Text' }).getByLabel('Paragraph').fill(campaign.text)
  return editor
}
