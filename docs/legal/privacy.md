<!--
  Template. Replace every [PLACEHOLDER] and have the text reviewed for your jurisdiction
  before publishing. Headings start at ## because the page renders its own title. postit
  strips this HTML comment from the served page.
-->

## Who this policy covers

This privacy policy describes how [OPERATOR NAME] ("the operator") handles personal data in
this deployment of postit. It applies to people who sign in to postit and to people who
receive email sent through postit.

Effective date: [EFFECTIVE DATE].

## Data collected

- **Sign-in identity.** Your identity provider sends postit your subject identifier, email
  address, and display name. postit does not store your password.
- **Connected accounts.** When you connect a social account, postit stores the account
  identifier, display name, and authorization tokens or credentials. Tokens and credentials
  are sealed in the deployment's vault.
- **Content.** Posts, drafts, media uploads, brand profiles, campaigns, target groups, and
  writing styles you create. Location, camera data, and other hidden data are removed
  from the images and videos you upload, and the original upload is deleted after processing.
- **Contacts and email.** Contacts you import or create, their consent status, contact list
  memberships, suppressions, and email address hashes, plus campaign delivery records.
- **Email activity.** For each campaign email, postit records whether it was delivered,
  bounced, reported as spam, or unsubscribed from, and when the recipient clicks a link in
  it. Links in campaign emails pass through this deployment to count clicks. If the sender
  turns on open tracking, which is off by default, the email also contains an invisible image
  that records when it is opened.
- **Comments from social platforms.** When postit reads comments from an account you connect,
  it stores the comment text and the commenter's name and handle.
- **Notification devices.** When you turn on push notifications, postit stores the push
  address and keys of your browser or device, sealed in the vault, and a device label.
- **AI drafting.** AI provider settings and API keys you add are stored sealed in the vault.
  Prompts and responses are sent to the AI provider you choose. A provider may keep data
  under its own terms. postit keeps the text of your prompts only if you turn that on in your
  preferences, and clears it after 30 days; generation records are kept for 365 days.
- **Audit and operational records.** Audit entries record actions with your user identifier,
  and for 90 days may include the IP address from which you acted. Notifications, delivery
  attempts, inbox items, direct sends, and email events are kept for the periods below.

## How long data is kept

Default retention periods in this deployment:

- Read notifications: 90 days.
- Delivery attempts, inbox items, direct sends, and email events: 180 days.
- AI generation prompts, when you choose to keep them: 30 days; generation records: 365 days.
- Audit entries: 365 days; IP addresses in audit entries: 90 days.
- Contact and account import reports: 30 days.

Data you delete before its retention period ends is removed or anonymized sooner, as the
data-deletion page describes.

## Who receives data

- **The identity provider** that signs you in, to authenticate you.
- **The operator's email relay** for account and notification email, and **each user's own
  email sending method** for email campaigns that user sends.
- **Your browser's push service or a UnifiedPush push service**, when notifications are
  enabled, to deliver them.
- **The social platforms you connect**, when postit uploads, publishes, or reads data on
  your instruction.
- **The AI provider you configure**, when you use AI drafting.
- **The hosting provider**, [HOSTING PROVIDER NAME], which operates the servers this
  deployment runs on.

Data is shared only as needed for these functions or when required by law.

## Your rights

You can review and update most of your data in the app, disconnect accounts at any time, and
delete your account in Profile. For access, correction, deletion, or objection requests that
you cannot complete in the app, contact the operator using the details below. You may also
have the right to complain to your local data protection authority.

## Contact

[OPERATOR NAME]

Email: [CONTACT EMAIL]

[POSTAL ADDRESS]

Effective date: [EFFECTIVE DATE].
