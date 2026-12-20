# Telling apart two workspaces whose owners share a name

Found in the 2026-12-20 verification run (`2026-11-28-d4d-email-onboarding-verification.md`, entry 1):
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
