import { expect, test } from '@playwright/test'
import {
  addContact,
  connectEmail,
  createList,
  literal,
  offerPlatforms,
  OWNER,
  ownerPassword,
  publishNow,
  saveDraft,
  signedIn,
  startCampaign,
  uploadPicture,
} from './support.ts'

test.skip(
  !process.env.POSTIT_E2E,
  'opt-in: needs the dev stack, Zitadel, and an SMTP tool such as Papercut ' +
    '(POSTIT_E2E_SMTP_HOST and POSTIT_E2E_SMTP_PORT say where it listens as the server sees it)',
)

// The D4d slice end to end: the owner connects an email account and checks its domain, builds a contact list by hand
// and from a file, writes an email campaign with every kind of block, previews it at both widths under the real
// content security policy (which jsdom never applies), sends a test to herself, and publishes it live to the list.
// The steps share the dev stack's state, so they run in order. The received mail is checked by eye in Papercut (see
// the slice's verification file).
// Each step signs in through Zitadel first, which alone can take most of the default 30 seconds.
test.describe.configure({ mode: 'serial', timeout: 120_000 })

// A per-run suffix keeps the names unique, so the spec can run again on the same database.
const RUN = Date.now().toString(36)
// An owner has at most one email sending method, so the account keeps one name and a later run reuses it.
const ACCOUNT = 'e2e-mailer'
const LIST = `e2e list ${RUN}`
const PICTURE = `e2e-mail-picture-${RUN}.png`
const SUBJECT = `E2E spring news ${RUN}`
const HEADING = `Spring news ${RUN}`
const address = (name: string) => `${name}-${RUN}@example.test`
const IMPORTED = ['one', 'two', 'three'].map((n) => address(`csv-${n}`))
const EXTERNAL_IMAGE = 'https://example.com/e2e-external.png'
const RAW_HTML =
  '<p>Raw block <a href="https://example.com/raw-link">raw link</a></p>' +
  '<script>window.__e2eScript = true</script>' +
  `<img src="${EXTERNAL_IMAGE}" alt="external picture">`

test('the admin offers the email platform', async ({ browser }) => {
  const admin = await signedIn(browser, OWNER, ownerPassword())
  await offerPlatforms(admin, ['Email'])
})

test('the owner connects an email account and checks its sending domain', async ({ browser }) => {
  const owner = await signedIn(browser, OWNER, ownerPassword())
  await owner.goto('/accounts')
  const connected = await owner
    .getByRole('link', { name: ACCOUNT })
    .first()
    .waitFor({ timeout: 5_000 })
    .then(
      () => true,
      () => false,
    )
  if (!connected) {
    await connectEmail(owner, { name: ACCOUNT, address: 'news@example.test' })
    await owner.goto('/accounts')
  }
  await owner.getByRole('link', { name: ACCOUNT }).first().click()
  await expect(owner.getByRole('heading', { name: 'Sending domain' })).toBeVisible()
  await owner.getByRole('button', { name: 'Check my domain' }).click()
  // Whatever the lookups find, each of the three records gets a row with its status.
  for (const record of ['SPF', 'DKIM', 'DMARC']) {
    await expect(owner.getByText(record, { exact: true })).toBeVisible({ timeout: 30_000 })
  }
})

test('the owner makes a list, adds three contacts by hand, and imports three from a file', async ({ browser }) => {
  const owner = await signedIn(browser, OWNER, ownerPassword())
  await createList(owner, LIST)
  await addContact(owner, { email: address('ada'), firstName: 'Ada', list: LIST })
  await addContact(owner, { email: address('nameless'), list: LIST })
  await addContact(owner, { email: address('gone'), list: LIST, unsubscribed: true })

  await owner.goto('/contacts/import')
  await owner.locator('input[type=file]').setInputFiles({
    name: 'contacts.csv',
    mimeType: 'text/csv',
    // Headers the guesser does not recognize, so the mapping is done by hand.
    buffer: Buffer.from(['Address,Origin', ...IMPORTED.map((a) => `${a},e2e file`), ''].join('\n')),
  })
  await expect(owner.getByRole('heading', { name: 'Which column is which' })).toBeVisible()
  await owner.getByRole('combobox', { name: 'Email (required)', exact: true }).click()
  await owner.getByRole('option', { name: 'Address', exact: true }).click()
  await owner.getByRole('combobox', { name: 'Where they agreed to hear from you (required)', exact: true }).click()
  await owner.getByRole('option', { name: 'Origin', exact: true }).click()
  await owner.getByRole('combobox', { name: 'Add to list', exact: true }).click()
  await owner.getByRole('option', { name: LIST, exact: true }).click()
  await owner.getByRole('checkbox', { name: /Everyone in this file agreed/ }).check()
  await owner.getByRole('button', { name: 'Start import' }).click()
  await expect(owner.getByText('Import finished')).toBeVisible({ timeout: 60_000 })
  await expect(owner.getByText('3 contacts imported')).toBeVisible()

  // The list holds all six.
  await owner.goto('/contacts/lists')
  await expect(
    owner.getByRole('row').filter({ hasText: LIST }).getByRole('cell', { name: '6', exact: true }),
  ).toBeVisible()
})

test('the owner writes the campaign, previews it under the real policy, sends a test, and publishes it', async ({
  browser,
}) => {
  const owner = await signedIn(browser, OWNER, ownerPassword())
  await uploadPicture(owner, PICTURE, 160)

  // The policy is the server's own, so only a real browser against the real stack can say what it blocks.
  const violations: string[] = []
  owner.on('console', (message) => {
    if (/Content Security Policy/i.test(message.text())) violations.push(message.text())
  })

  const editor = await startCampaign(owner, {
    account: ACCOUNT,
    list: LIST,
    subject: SUBJECT,
    heading: HEADING,
    text: 'Hello {{first_name|there}}, the spring menu is out.',
  })

  // An image from the library, with its alt text.
  await editor.getByRole('button', { name: 'Add block' }).click()
  await owner.getByRole('menuitem', { name: 'Image', exact: true }).click()
  const image = editor.getByRole('listitem', { name: 'Block 3: Image' })
  await image.getByRole('button', { name: 'Pick an image' }).click()
  await owner.getByRole('dialog').getByRole('button', { name: PICTURE }).first().click()
  await owner
    .getByRole('dialog')
    .getByRole('button', { name: /Use 1 file/ })
    .click()
  await image.getByLabel('Alt text').fill('The spring menu')

  // A button.
  await editor.getByRole('button', { name: 'Add block' }).click()
  await owner.getByRole('menuitem', { name: 'Button', exact: true }).click()
  const button = editor.getByRole('listitem', { name: 'Block 4: Button' })
  await button.getByLabel('Button text').fill('See the menu')
  await button.getByLabel('Link', { exact: true }).fill('https://example.com/menu')

  // Raw HTML with a link, a script, and a picture from another site.
  await editor.getByRole('button', { name: 'Add block' }).click()
  await owner.getByRole('menuitem', { name: 'Raw HTML', exact: true }).click()
  await editor.getByRole('listitem', { name: 'Block 5: Raw HTML' }).getByLabel('HTML', { exact: true }).fill(RAW_HTML)

  // The preview, at both widths. It re-renders after each pause in typing, so first wait for what only the final
  // render holds (the raw block's link text); the heading showing in the frame also means the policy lets the frame
  // load its document.
  const preview = owner.locator('iframe[title="Email preview"]')
  const frame = owner.frameLocator('iframe[title="Email preview"]')
  await expect(frame.getByText('raw link')).toBeVisible({ timeout: 30_000 })
  await expect(frame.getByRole('heading', { name: HEADING })).toBeVisible()
  await expect(frame.getByText(/Hello Alex/)).toBeVisible()
  await expect(preview).toHaveAttribute('data-width', '600')
  await owner.getByRole('radio', { name: 'Phone' }).click()
  await expect(preview).toHaveAttribute('data-width', '375')
  await owner.getByRole('radio', { name: 'Desktop' }).click()
  await expect(preview).toHaveAttribute('data-width', '600')

  // The script is gone from the document the frame holds, the external picture is announced as not shown there, and
  // the only thing the policy blocked is that picture (the browser reports it once the frame asks for it).
  await expect.poll(() => violations.some((v) => v.includes(EXTERNAL_IMAGE) && v.includes('img-src'))).toBe(true)
  await expect.poll(() => violations.filter((v) => !v.includes('img-src'))).toEqual([])
  await expect(frame.locator('script')).toHaveCount(0)
  await expect(owner.getByText('Images from other sites show in the sent email but not in this preview.')).toBeVisible()

  // The plain-text part.
  await owner.getByRole('tab', { name: 'Plain text' }).click()
  await expect(owner.getByText(/Hello Alex/)).toBeVisible()

  // A test to the owner's own address.
  await owner.getByRole('button', { name: 'Send a test to me' }).click()
  await expect(owner.getByText(/Sent to your address/)).toBeVisible({ timeout: 120_000 })

  // Save, then publish live to the list.
  await saveDraft(owner)
  await expect(owner.getByRole('checkbox', { name: literal(LIST) })).toBeChecked()
  await publishNow(owner)
})
