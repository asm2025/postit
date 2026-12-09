import { expect, test } from '@playwright/test'
import {
  composePost,
  connectMock,
  DELEGATE,
  delegatePassword,
  offerPlatforms,
  openPublishedPost,
  OWNER,
  ownerPassword,
  scheduleLive,
  signedIn,
  uploadPicture,
} from './support.ts'

test.skip(!process.env.POSTIT_E2E, 'opt-in: needs the dev stack (cargo dev, for the mock platforms) and Zitadel')

// The D4b slice end to end, in the order a person meets it: media, brand and campaign, a composed post, a dry run,
// a scheduled live publish that goes out, and the same by a delegate. The steps share the dev stack's state, so
// they run in order.
test.describe.configure({ mode: 'serial' })

const ACCOUNT = 'e2e-pub'
// A per-run suffix keeps the names unique, so the spec can run again on the same database.
const RUN = Date.now().toString(36)
const CAMPAIGN = `e2e spring ${RUN}`
const POST = `Fresh loaves at eight, e2e run ${RUN}`
const PICTURE = `e2e-picture-${RUN}.png`

test('the owner uploads a picture and sees its thumbnail', async ({ browser }) => {
  const owner = await signedIn(browser, OWNER, ownerPassword())
  // Only the credential mock: this spec never connects through OAuth, and dev builds register no Mock OAuth.
  await offerPlatforms(owner, ['Mock'])
  await connectMock(owner, ACCOUNT)
  await uploadPicture(owner, PICTURE, 600)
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
  await owner.getByRole('link', { name: POST }).first().click()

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
  await owner.goto('/compose')
  await owner.getByRole('link', { name: POST }).first().click()
  await scheduleLive(owner)

  await owner.goto('/queue')
  await expect(owner.getByRole('link', { name: POST }).first()).toBeVisible()

  // The worker publishes it when the time comes; history shows it with its link on the platform.
  await openPublishedPost(owner, POST)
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
  await composePost(delegate, ACCOUNT, 'A delegate wrote this, e2e run')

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
