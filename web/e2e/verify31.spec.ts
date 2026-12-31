import { test, expect } from '@playwright/test'
import { connectEmail, startCampaign, signedIn, OWNER, ownerPassword } from './support.ts'
test('connect a second Papercut account and save a draft while Android is on Home', async ({ browser }) => {
  test.setTimeout(120000)
  const owner = await signedIn(browser, OWNER, ownerPassword())
  const account = 'Fresh Pixel Mail'
  await connectEmail(owner, { name: account, address: 'fresh31@example.test' })
  await startCampaign(owner, {
    account,
    list: 'VerifyD6C2',
    subject: 'Fresh Pixel draft',
    heading: 'Android refresh check',
    text: 'Created after Home loaded',
  })
  await owner.getByRole('button', { name: 'Save draft' }).click()
  await expect(owner.getByText('All changes saved.')).toBeVisible()
  await expect(owner).toHaveURL(/\/compose\/[0-9a-f-]+$/)
})
