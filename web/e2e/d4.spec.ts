import { expect, test } from '@playwright/test'
import { STACK } from '../playwright.config.ts'
import {
  addContact,
  composePost,
  connectEmail,
  connectMock,
  createList,
  DELEGATE,
  delegatePassword,
  ensureApproved,
  literal,
  login,
  offerPlatforms,
  openPublishedPost,
  OWNER,
  ownerPassword,
  publishNow,
  saveDraft,
  scheduleLive,
  signedIn,
  startCampaign,
} from './support.ts'

const FRESH = process.env.POSTIT_E2E_FRESH_EMAIL ?? ''
const freshPassword = () => process.env.POSTIT_E2E_FRESH_PASSWORD ?? ''

test.skip(
  !process.env.POSTIT_E2E || !FRESH || !freshPassword(),
  'opt-in: needs the dev stack (cargo dev, for the mock platforms), Zitadel, an SMTP tool such as Papercut, and a ' +
    'user that has never signed in (POSTIT_E2E_FRESH_EMAIL and POSTIT_E2E_FRESH_PASSWORD; create it in Zitadel first)',
)

// The plan 03 exit spec: a person who has never used postit is approved, sets up, connects a mock account, composes
// and schedules a post that goes out, and sends an email campaign; then a delegate with publish does the same in
// that person's workspace. The steps share the dev stack's state and the fresh user is used once, so the spec is not
// re-runnable on one database. The received mail is checked by eye in Papercut.
test.describe.configure({ mode: 'serial' })

const RUN = Date.now().toString(36)
const MOCK = `e2e-exit-mock-${RUN}`
const MAILER = `e2e-exit-mailer-${RUN}`
const LIST = `e2e exit list ${RUN}`
const POST = `Exit flow post, e2e run ${RUN}`
const DELEGATE_POST = `A delegate wrote this, exit flow ${RUN}`

// The fresh user's display name, read from the users page when the admin approves; the delegate's workspace
// switcher names the workspace after it.
let freshName = ''

test('a new user waits, the admin approves, and setup starts', async ({ browser }) => {
  const admin = await signedIn(browser, OWNER, ownerPassword())
  await offerPlatforms(admin, ['Mock', 'Email'])

  // Signing in is not enough: a first sign-in is pending until an admin approves.
  const page = await (await browser.newContext(STACK)).newPage()
  await login(page, FRESH, freshPassword())
  await expect(page.getByRole('heading', { name: 'Waiting for approval' })).toBeVisible()

  await admin.goto('/users')
  await admin.getByRole('searchbox').fill(FRESH)
  const row = admin.getByRole('row').filter({ hasText: FRESH })
  await expect(row).toBeVisible()
  // The name cell's own element (a span, or a link for the signed-in user), not the whole cell.
  freshName = ((await row.locator('td [dir=auto]').first().textContent()) ?? '').trim()
  await row.getByRole('button', { name: /^Actions for / }).click()
  await admin.getByRole('menuitem', { name: 'Approve' }).click()

  // The next load lands on the first-run setup.
  await page.reload()
  await expect(page).toHaveURL(/\/setup$/)
  await expect(page.getByRole('heading', { name: 'Set up postit' })).toBeVisible()
})

test('the new user goes through setup, skips the AI key, and connects a mock account', async ({ browser }) => {
  const user = await signedIn(browser, FRESH, freshPassword())
  await expect(user).toHaveURL(/\/setup$/)

  // Time zone, then the brand.
  await expect(user.getByRole('heading', { name: 'Time zone' })).toBeVisible()
  await user.getByRole('button', { name: 'Next', exact: true }).click()
  await expect(user.getByRole('heading', { name: 'Describe your brand' })).toBeVisible()
  await user.getByLabel('What your business does').fill('We bake bread for the neighborhood.')
  await user.getByRole('button', { name: 'Next', exact: true }).click()

  // The account step sends them to connect one and brings them back.
  await expect(user.getByRole('heading', { name: 'Connect an account' })).toBeVisible()
  await user.getByRole('button', { name: 'Connect an account' }).click()
  await expect(user).toHaveURL(/\/accounts\/connect$/)
  await connectMock(user, MOCK, /\/setup$/)

  // Back on the wizard, which resumes at the first step not done (the time zone when the browser is in UTC, the AI
  // step when this server has a drafter). Skip on until the last step shows Finish; the AI key stays unset.
  const finish = user.getByRole('button', { name: 'Finish', exact: true })
  await expect(user.getByText(/^Step \d+ of \d+$/)).toBeVisible()
  for (let i = 0; i < 6 && !(await finish.isVisible()); i++) {
    await user.getByRole('button', { name: 'Skip', exact: true }).click()
  }
  await finish.click()
  await expect(user).toHaveURL(/\/$/)
  await expect(user.getByRole('navigation', { name: 'Main' })).toBeVisible()
})

test('the new user composes, schedules, and sees the post published', async ({ browser }) => {
  // Two minutes of waiting for the worker, then up to four for history: past the default 30 s.
  test.setTimeout(7 * 60_000)
  const user = await signedIn(browser, FRESH, freshPassword())
  await composePost(user, MOCK, POST)
  await scheduleLive(user)
  await user.goto('/queue')
  await expect(user.getByRole('link', { name: POST }).first()).toBeVisible()
  await openPublishedPost(user, POST)
})

test('the new user sends a campaign to a contact', async ({ browser }) => {
  const user = await signedIn(browser, FRESH, freshPassword())
  await connectEmail(user, { name: MAILER, address: `exit-${RUN}@example.test` })
  await createList(user, LIST)
  await addContact(user, { email: `exit-reader-${RUN}@example.test`, firstName: 'Reader', list: LIST })

  await startCampaign(user, {
    account: MAILER,
    list: LIST,
    subject: `Exit flow ${RUN}`,
    heading: 'Hello from the exit flow',
    text: 'Hello {{first_name|there}}, this went through Papercut.',
  })
  await saveDraft(user)
  await publishNow(user)
})

test('a delegate with publish does the same in that workspace', async ({ browser }) => {
  await ensureApproved(browser, DELEGATE, delegatePassword())
  const owner = await signedIn(browser, FRESH, freshPassword())
  await owner.goto('/delegations')
  await owner.getByRole('button', { name: 'Give access' }).click()
  const grant = owner.getByRole('dialog')
  await grant.getByLabel('Their email').fill(DELEGATE)
  await expect(grant.getByText(/Found:/)).toBeVisible()
  await grant.getByRole('combobox', { name: 'Access level' }).click()
  await owner.getByRole('option', { name: 'Publish' }).click()
  await grant.getByRole('button', { name: 'Give access' }).click()
  await expect(grant).toHaveCount(0)

  const delegate = await signedIn(browser, DELEGATE, delegatePassword())
  await delegate.getByRole('combobox', { name: 'Workspace' }).click()
  await delegate
    .getByRole('option', { name: new RegExp(`${literal(freshName).source}'s workspace · Can publish`) })
    .click()

  // A post to the mock account, published now with the confirmation tick.
  await composePost(delegate, MOCK, DELEGATE_POST)
  await publishNow(delegate)

  // A campaign to the owner's list.
  await startCampaign(delegate, {
    account: MAILER,
    list: LIST,
    subject: `Exit flow delegate ${RUN}`,
    heading: 'Hello from a delegate',
    text: 'Hello {{first_name|there}}, a delegate sent this.',
  })
  await saveDraft(delegate)
  await publishNow(delegate)
})
