import { expect, test, type Browser, type Locator, type Page } from '@playwright/test'
import { connectMock, offerPlatforms, OWNER, ownerPassword, signedIn as signedInAs } from './support.ts'

test.skip(
  !process.env.POSTIT_E2E || !process.env.POSTIT_E2E_AI_PRESET || !process.env.POSTIT_E2E_AI_KEY,
  'opt-in: needs the dev stack (cargo dev, for the mock platforms), Zitadel, and a real provider key ' +
    '(POSTIT_E2E_AI_PRESET is the display name of a preset on the add page, POSTIT_E2E_AI_KEY its API key, and ' +
    'POSTIT_E2E_AI_MODEL the default model for a preset that has none, such as OpenAI)',
)

// The D4c slice end to end: the owner adds an AI provider, tests it, drafts for two accounts in the composer,
// edits one variant, dry-runs and publishes live; then random mode makes a draft that is saved. The steps share
// the dev stack's state, so they run in order. The provider key is the maintainer's and is typed into the form
// only; it is never written anywhere else.
test.describe.configure({ mode: 'serial' })

const FIRST = 'e2e-ai-one'
const SECOND = 'e2e-ai-two'
const EDITED = 'Edited by hand, e2e run.'

const presetName = () => process.env.POSTIT_E2E_AI_PRESET ?? ''
const providerKey = () => process.env.POSTIT_E2E_AI_KEY ?? ''
const providerModel = () => process.env.POSTIT_E2E_AI_MODEL ?? ''

// Earlier runs leave providers with the preset's name, so each run renames its own to a name no other has.
const ownName = `e2e-${presetName().toLowerCase().replaceAll(/\W+/g, '-')}-${String(Date.now())}`

const signedIn = (browser: Browser) => signedInAs(browser, OWNER, ownerPassword())

/** Writes with the provider this run added, when the owner has more than one. */
async function pickProvider(scope: Locator, page: Page) {
  const picker = scope.getByRole('combobox', { name: 'Provider' })
  if ((await picker.count()) === 0) return
  await picker.click()
  await page.getByRole('option', { name: ownName, exact: true }).click()
}

test('the owner adds a provider from a preset and sees its test result', async ({ browser }) => {
  const owner = await signedIn(browser)
  // Only the credential mock: this spec never connects through OAuth, and dev builds register no Mock OAuth.
  await offerPlatforms(owner, ['Mock'])
  await connectMock(owner, FIRST)
  await connectMock(owner, SECOND)

  await owner.goto('/ai/new')
  await owner.getByRole('button', { name: `Choose ${presetName()}` }).click()
  await owner.getByLabel(/^API key/).fill(providerKey())
  // Some presets name no default model (OpenAI): without one, every request must pick a model.
  if (providerModel()) await owner.getByLabel('Default model (optional)').fill(providerModel())
  await owner.getByRole('button', { name: 'Add provider' }).click()

  // The first test ran once after create and its result is on the provider's page.
  await expect(owner).toHaveURL(/\/ai\/[0-9a-f-]+$/)
  await expect(
    owner.getByRole('status').filter({ hasText: /answered|refused|limiting|not available|does not know|no credit/ }),
  ).toBeVisible({
    timeout: 60_000,
  })
  // Where the service lists models, the provider page reads them all (a preset with no listing has no button).
  const showAll = owner.getByRole('button', { name: 'Show all models' })
  if (await showAll.isVisible()) {
    await showAll.click()
    const listed = owner.getByText('From the provider')
    await expect(listed.first()).toBeVisible({ timeout: 60_000 })
    const names = await owner.getByRole('listitem').filter({ hasText: 'From the provider' }).allInnerTexts()
    console.log(`${presetName()} lists ${String(names.length)} models:`, names.map((n) => n.split('\n')[0]).join(', '))
  }
  // Name it for this run, so the composer can tell it from the providers earlier runs left.
  await owner.getByRole('textbox', { name: 'Name', exact: true }).fill(ownName)
  await owner.getByRole('button', { name: 'Rename' }).click()
  await expect(owner.getByRole('heading', { level: 1, name: ownName })).toBeVisible()
  // The key is never shown again.
  await expect(owner.getByText(providerKey())).toHaveCount(0)
  await expect(owner.getByLabel('Replace the key')).toHaveValue('')
})

test('the owner drafts for two accounts, edits one variant, dry-runs, and publishes live', async ({ browser }) => {
  // A real provider can take most of a minute to write two variants.
  test.setTimeout(180_000)
  const owner = await signedIn(browser)
  await owner.goto('/compose/new')
  await owner.getByRole('checkbox', { name: FIRST }).check()
  await owner.getByRole('checkbox', { name: SECOND }).check()
  await owner.getByRole('button', { name: 'Write with AI' }).click()
  const panel = owner.getByRole('region', { name: 'Write with AI' })
  await panel.getByLabel('What should the posts be about?').fill('A short post about fresh bread at eight, e2e run.')
  await pickProvider(panel, owner)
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
  test.setTimeout(180_000)
  const owner = await signedIn(browser)
  await owner.goto('/compose/new')
  await owner.getByRole('button', { name: 'Let AI write it' }).click()
  await expect(owner).toHaveURL(/mode=ai/)
  await owner.getByRole('checkbox', { name: FIRST }).check()
  await owner.getByLabel('What should the posts be about?').fill('Surprise me with a post about our bakery, e2e run.')
  await pickProvider(owner.locator('main'), owner)
  await owner.getByRole('button', { name: 'Write the posts' }).click()

  // It lands in the editor, where it is edited and saved like any other draft.
  await expect(owner.locator('#post-text')).not.toHaveValue('', { timeout: 120_000 })
  await expect(owner).not.toHaveURL(/mode=ai/)
  await owner.getByRole('button', { name: 'Save draft' }).click()
  await expect(owner.getByText('All changes saved.')).toBeVisible()
  await expect(owner).toHaveURL(/\/compose\/[0-9a-f-]+$/)
})
