# Telling apart two workspaces whose owners share a name

Found in the 2026-12-20 verification run (`2026-11-28-d4d-email-onboarding-verification-done.md`, entry 1):
a delegate who holds grants from two owners with the same display name sees two identical entries in the
sidebar's workspace switcher ("Fresh E2E's workspace · Publish"), and the banner, the "Open …'s workspace"
buttons on the delegations page, and the composer's "That post is in …'s workspace" read the same for both.
Nothing in the UI can tell them apart, because `WorkspaceDto.owner` (`DelegationUserDto`) carries only `id`,
`display_name`, and `status`.

Not fixed in the run, because the fix shows a delegate something about the owner they do not see today, which is
a product decision, and it changes the API, the generated clients, and both apps.

## Decision needed

What tells two same-name owners apart:

1. **The owner's verified email** (recommended). The owner granted access by the delegate's email, and a
   delegate acting in the workspace already sees all of its content, so the address reveals little. It is
   stable and meaningful to the person.
2. **A short suffix only on a clash**, such as the grant's start date ("since 3 Dec"). No new personal data,
   but it reads oddly and changes when the grant is renewed.

## Tasks (for option 1)

1. `backend/crates/api` (the delegation DTOs): add `email: Option<String>` to `DelegationUserDto`, the owner's
   current verified email, `None` when it has none. Fill it in the workspaces and delegations queries in
   `postit-data` (the owner side only; the owner already sees the delegate's email on the delegations page).
   A test in the `me/workspaces` API tests checks it for an owner with and without an email.
2. `cargo xtask openapi` (web schema and `mobile/lib/api`).
3. `web/src/workspace/WorkspaceSwitcher.tsx`: when two delegated workspaces share `owner.display_name`, the
   label and the narrow `short` label add the email ("Fresh E2E (fresh@postit.com)'s workspace"; one i18n key
   `workspace.ofWithEmail`). Unique names stay as they are. A test renders two same-name owners.
4. The same disambiguation for the banner and `delegations.open`, through one helper
   (`workspace/ownerLabel.ts`) the three places call.
5. Update the "Findings left open" note in the d4d verification file's entry 1 to point at this plan as done.

## Trigger

Before D6 (the mobile workspace switcher has the same gap), or earlier when the maintainer decides the option.

## Done 2026-12-21

The maintainer chose option 1 and suggested the email as hover text. Both are in:

- `DelegationUserDto.email` is an owner's verified email (null otherwise), on every grant's owner and every workspace
  owner, and always null for a delegate, so an owner never learns a delegate's address beyond the one they typed
  (`postit-data` views select it, `postit-identity` carries it, the `me/workspaces` API test checks a verified and an
  unverified owner). The delegation leak test checks that the owner's responses never carry the delegate's email and
  that the logs carry none.
- `web/src/workspace/ownerLabel.ts`: `ownerLabel` adds the email after the name only when another owner has the same
  name (case and spaces ignored); `ownerTitle` is the hover text. The switcher (label, narrow label, trigger and
  option tooltips), the banner, the delegations page's received tab (owner cell, Open and Leave labels, leave
  confirmation), and the composer's "That post is in …'s workspace" use them.
- Tests: `ownerLabel.test.ts`, and `Shell.test.tsx` renders two same-name owners plus a unique one.
- The mobile client is regenerated; its switcher (D6) should call the same rule.
