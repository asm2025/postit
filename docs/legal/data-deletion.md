<!--
  Template. Replace every [PLACEHOLDER] and have the text reviewed for your jurisdiction
  before publishing. Headings start at ## because the page renders its own title. postit
  strips this HTML comment from the served page.
-->

## Delete your postit account

You can delete your own account in the app:

1. Open **Profile**.
2. Choose **Delete my postit account**.
3. Confirm by entering your display name.

This action cannot be undone. Your access is blocked at once, and delegations in both
directions are deactivated.

## What happens next

A background job then completes the deletion:

- Pending publish jobs are canceled.
- Platform tokens are revoked at each provider where the platform supports it.
- Uploads scheduled natively on a platform that have not gone live yet are deleted through
  the platform where it supports this.
- Data owned by your account is deleted, including contacts, suppressions, inbox items,
  metrics, media, push endpoints, delegations, preferences, and limits.
- Audit entries are pseudonymized: your user identifier is replaced with a one-way
  pseudonym, and IP addresses from your actions are cleared.
- Your user record is deleted last.

If you sign in again later, you get a new account that waits for admin approval.

## What deletion does not remove

- **Your identity provider account.** postit does not delete your sign-in account at the
  identity provider. Remove it there if you want it deleted.
- **Content already published.** Posts and other content already published on a social
  platform stay on that platform. Delete them there if needed.
- **Platform-scheduled posts.** A post a platform already holds on its own schedule may
  still go live when the platform does not let postit delete it. Such posts are reported to
  the operator.
- **Records kept by law.** The operator may keep limited records where the law requires it.

## Disconnect one social account

To remove only one connected account, open **Accounts**, choose the account, and disconnect
it. postit removes the stored authorization and revokes it at the platform where supported.
Your other data stays.

## Email recipients

Every email sent through postit includes an unsubscribe link. Unsubscribing adds the address
to the suppression list so it is not sent again. To request deletion of a contact's data,
email [CONTACT EMAIL].

## Platform deauthorization and deletion callbacks

When a connected platform supports deauthorization or data-deletion callbacks (for example
Meta), the operator registers these URLs with that platform:

- `{server.public_url}/api/v1/platforms/{id}/events/deauthorize`
- `{server.public_url}/api/v1/platforms/{id}/events/data_deletion`

When such a platform calls them, postit removes the stored authorization for the affected
connection and processes the request consistently with this page. This page's public URL is
submitted as the deletion instructions URL in those platform settings.

## If you cannot sign in

Email [CONTACT EMAIL] from the address linked to your account and describe your deletion
request. The operator will verify the request and delete the account.

## Contact

[OPERATOR NAME]

Email: [CONTACT EMAIL]

[POSTAL ADDRESS]

Effective date: [EFFECTIVE DATE].
