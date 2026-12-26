import { expect, test, type Response } from '@playwright/test'
import { DELEGATE, literal, OWNER, ownerPassword, signedIn } from './support.ts'

test.skip(!process.env.POSTIT_E2E, 'opt-in: needs the dev stack and Zitadel')

test('a reload keeps the user signed in without a password', async ({ browser }) => {
  const page = await signedIn(browser, OWNER, ownerPassword())
  const passwordPages: string[] = []
  const seen: Promise<void>[] = []
  const onResponse = (response: Response) => {
    if (response.request().resourceType() !== 'document' || !response.url().includes('/ui/v2/login')) return
    seen.push(
      response
        .text()
        .then((text) => {
          if (/type=["']password["']/.test(text)) passwordPages.push(response.url())
        })
        .catch(() => undefined),
    )
  }
  page.on('response', onResponse)
  await page.reload()
  await expect(page.getByRole('navigation', { name: 'Main' })).toBeVisible()
  page.off('response', onResponse)
  await Promise.all(seen)
  expect(passwordPages).toEqual([])
  await expect(page.locator('input[type="password"]')).toHaveCount(0)
})

test("a reload with another user's hint asks for that user's password", async ({ browser }) => {
  const page = await signedIn(browser, OWNER, ownerPassword())
  await page.evaluate((hint) => {
    localStorage.setItem('postit.loginHint', hint)
  }, DELEGATE)
  await page.reload()
  await expect(page.getByLabel('Password', { exact: true })).toBeVisible()
  await expect(page.locator('body')).not.toContainText('No active session found')
})

test("signing out ends on postit's sign-in page", async ({ browser }) => {
  const page = await signedIn(browser, OWNER, ownerPassword())
  await page.getByRole('button', { name: literal(OWNER) }).click()
  await page.getByRole('menuitem', { name: 'Sign out' }).click()
  await expect(page.getByRole('button', { name: 'Sign in' }).first()).toBeVisible()
  await page.reload()
  await expect(page.getByRole('button', { name: 'Sign in' }).first()).toBeVisible()
})
