import { expect, test, type Browser, type Page } from '@playwright/test'
import { STACK } from '../playwright.config.ts'
import { login } from './support.ts'

test.skip(
  !process.env.POSTIT_E2E || !process.env.POSTIT_E2E_AI_PRESET || !process.env.POSTIT_E2E_AI_KEY,
  'opt-in: needs the dev stack (cargo dev, for the mock platforms), Zitadel, and a real provider key ' +
    '(POSTIT_E2E_AI_PRESET is the display name of a preset on the add page, POSTIT_E2E_AI_KEY its API key)',
)

// The D4c slice end to end: the owner adds an AI provider, tests it, drafts for two accounts in the composer,
// edits one variant, dry-runs and publishes live; then random mode makes a draft that is saved. The steps share
// the dev stack's state, so they run in order. The provider key is the maintainer's and is typed into the form
// only; it is never written anywhere else.
test.describe.configure({ mode: 'serial' })

const OWNER = 'admin@postit.com'
const FIRST = 'e2e-ai-one'
const SECOND = 'e2e-ai-two'
const EDITED = 'Edited by hand, e2e run.'

const ownerPassword = () => process.env.POSTIT_ADMIN_PASSWORD ?? ''
const presetName = () => process.env.POSTIT_E2E_AI_PRESET ?? ''
const providerKey = () => process.env.POSTIT_E2E_AI_KEY ?? ''

async function signedIn(browser: Browser) {
  const page = await (await browser.newContext(STACK)).newPage()
  await login(page, OWNER, ownerPassword())
  await expect(page.getByRole('navigation', { name: 'Main' })).toBeVisible()
  return page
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

test('the owner adds a provider from a preset and sees its test result', async ({ browser }) => {
  const owner = await signedIn(browser)
  await owner.goto('/admin/platforms')
  // Only the credential mock: this spec never connects through OAuth, and dev builds register no Mock OAuth.
  for (const name of ['Mock']) {
    const toggle = owner.getByRole('switch', { name: `Offer ${name} to people` })
    if ((await toggle.getAttribute('aria-checked')) !== 'true') await toggle.click()
  }
  await connectMock(owner, FIRST)
  await connectMock(owner, SECOND)

  await owner.goto('/ai/new')
  await owner.getByRole('button', { name: `Choose ${presetName()}` }).click()
  await owner.getByLabel(/^API key/).fill(providerKey())
  await owner.getByRole('button', { name: 'Add provider' }).click()

  // The first test ran once after create and its result is on the provider's page.
  await expect(owner).toHaveURL(/\/ai\/[0-9a-f-]+$/)
  await expect(owner.getByRole('status').filter({ hasText: /answered|refused|limiting|not available/ })).toBeVisible({
    timeout: 60_000,
  })
  // The key is never shown again.
  await expect(owner.getByText(providerKey())).toHaveCount(0)
  await expect(owner.getByLabel('Replace the key')).toHaveValue('')
})

test('the owner drafts for two accounts, edits one variant, dry-runs, and publishes live', async ({ browser }) => {
  const owner = await signedIn(browser)
  await owner.goto('/compose/new')
  await owner.getByRole('checkbox', { name: FIRST }).check()
  await owner.getByRole('checkbox', { name: SECOND }).check()
  await owner.getByRole('button', { name: 'Write with AI' }).click()
  const panel = owner.getByRole('region', { name: 'Write with AI' })
  await panel.getByLabel('What should the posts be about?').fill('A short post about fresh bread at eight, e2e run.')
  await panel.getByRole('button', { name: 'Write the posts' }).click()
  await expect(panel.getByText(/The draft is filled in/)).toBeVisible({ timeout: 120_000 })
  await expect(owner.locator('#post-text')).not.toHaveValue('')
  await expect(owner.getByRole('switch', { name: 'Say this was made with AI' })).toBeChecked()

  // Edit one account's variant by hand, then save: the draft links to its generation.
  await owner.getByRole('tab', { name: SECOND }).click()
  await owner.getByLabel('What do you want to say?').last().fill(EDITED)
  await owner.getByRole('button', { name: 'Save draft' }).click()
  await expect(owner.getByText('All changes saved.')).toBeVisible()
  await expect(owner).toHaveURL(/\/compose\/[0-9a-f-]+$/)

  await owner.getByRole('button', { name: 'Publish', exact: true }).click()
  let dialog = owner.getByRole('dialog', { name: 'Publish this post' })
  await dialog.getByRole('switch', { name: 'Test run: nothing is posted' }).click()
  await dialog.getByRole('button', { name: 'Run a test' }).click()
  await expect(owner.getByText('Test run started.')).toBeVisible()

  await owner.getByRole('button', { name: 'Publish', exact: true }).click()
  dialog = owner.getByRole('dialog', { name: 'Publish this post' })
  await dialog.getByRole('checkbox', { name: /publishes for real/ }).check()
  await dialog.getByRole('button', { name: 'Publish now' }).click()
  await expect(owner.getByText(/Publishing now|Sent to the queue|going out/i).first()).toBeVisible()

  // The generation is in the history, linked to the post.
  await owner.goto('/ai/history')
  await expect(owner.getByRole('table', { name: 'Generation history' })).toBeVisible()
  await expect(owner.getByRole('link', { name: 'Open the post' }).first()).toBeVisible()
})

test('random mode makes a draft that is saved', async ({ browser }) => {
  const owner = await signedIn(browser)
  await owner.goto('/compose/new')
  await owner.getByRole('button', { name: 'Let AI write it' }).click()
  await expect(owner).toHaveURL(/mode=ai/)
  await owner.getByRole('checkbox', { name: FIRST }).check()
  await owner.getByLabel('What should the posts be about?').fill('Surprise me with a post about our bakery, e2e run.')
  await owner.getByRole('button', { name: 'Write the posts' }).click()

  // It lands in the editor, where it is edited and saved like any other draft.
  await expect(owner.locator('#post-text')).not.toHaveValue('', { timeout: 120_000 })
  await expect(owner).not.toHaveURL(/mode=ai/)
  await owner.getByRole('button', { name: 'Save draft' }).click()
  await expect(owner.getByText('All changes saved.')).toBeVisible()
  await expect(owner).toHaveURL(/\/compose\/[0-9a-f-]+$/)
})
