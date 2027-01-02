# Developer apps for reviewed platforms

The reviewed platforms need a developer app registered in each platform's own console
before users can connect accounts through postit. This checklist covers the five reviewed
platform providers, in roadmap order: TikTok, Google (YouTube), Meta (Facebook Pages,
Instagram, Threads), X, and LinkedIn.

## Order of work

No developer app is registered before G1. Registration and review need stable public URLs
for the legal pages and the OAuth callback; a free tunnel address changes on each start, so
it is suitable only for development experiments, not for a review submission.

TikTok is the first app to register after G1, immediately after the operator publishes the
edited legal pages on the public domain. Then register Google (YouTube), Meta (Facebook
Pages, Instagram, Threads), X, and LinkedIn, in that order, starting each as its F phase
approaches. Submission order is not build order: the F phases build TikTok, X, YouTube,
LinkedIn, Facebook, Instagram, and Threads.

Before registering any app:

1. Publish the edited legal pages from `docs/legal/` on the public domain (see
   [deployment.md](deployment.md#legal-pages)). Check that all three answer `200` signed out.
2. Read [Registering a platform developer app](deployment.md#registering-a-platform-developer-app)
   for the callback URL shape, the development tunnel, and each provider's redirect URI rules.
3. Store every app's ID and secret in `[platforms.<id>]` (see
   [configuration](configuration.md#platforms)). Keep secrets in the vault or pass them with
   `POSTIT__PLATFORMS__<ID>__CLIENT_SECRET_FILE`. Never commit them in a config file.
4. Verify the current scopes, products, review forms, and redirect URI rules at the start of
   the platform's F phase. Platforms change these often.

## Status tracker

Update this table as each app is registered and its review is submitted. No row is
registered in G0; all await G1.

| Platform | Environment | Status | App ID location | Notes | Last checked |
| --- | --- | --- | --- | --- | --- |
| TikTok | qa, production | Not registered (waits for G1) | `[platforms.tiktok]` `client_id`; secret in vault | Register in G1 right after the public legal pages are live; request Content Posting API audit | 2027-01-02 |
| Google (YouTube) | qa, production | Not registered | `[platforms.youtube]` `client_id`; secret in vault | OAuth consent screen and YouTube Data API v3 in Google Cloud console | 2027-01-02 |
| Meta (Facebook Pages, Instagram, Threads) | qa, production | Not registered | `[platforms.facebook]`, `[platforms.instagram]`, `[platforms.threads]`; secret in vault | Business verification plus App Review; deauthorize and data-deletion callbacks required | 2027-01-02 |
| X | qa, production | Not registered | `[platforms.x]` `client_id`; secret in vault | Paid access tier; OAuth 2.0 confidential client with PKCE | 2027-01-02 |
| LinkedIn | qa, production | Not registered | `[platforms.linkedin]` `client_id`; secret in vault | Share on LinkedIn is self-serve; Community Management API needs approval | 2027-01-02 |

## URLs for every platform

With `server.public_url` set to the deployment's API origin (default
`https://api.qa.postit.com` in qa and `https://api.postit.com` in production), the URLs
shared by every platform are:

| Purpose | URL |
| --- | --- |
| OAuth redirect URI | `{server.public_url}/api/v1/platforms/{id}/oauth/callback` |
| Deauthorization callback (Meta and future platforms) | `{server.public_url}/api/v1/platforms/{id}/events/deauthorize` |
| Data-deletion callback (Meta and future platforms) | `{server.public_url}/api/v1/platforms/{id}/events/data_deletion` |
| Privacy policy | `{server.public_url}/legal/privacy` |
| Terms of service | `{server.public_url}/legal/terms` |
| Data-deletion instructions | `{server.public_url}/legal/data-deletion` |

For a development tunnel, substitute the tunnel's `https` host (the address set as
`server.public_url`, for example `https://abc123.trycloudflare.com`) and register the same
paths. The tunnel address changes on each start, so update the developer app when it does.

Concrete defaults:

| Environment | API origin | Example OAuth redirect (TikTok) | Legal pages |
| --- | --- | --- | --- |
| Development tunnel | `https://<tunnel-host>` | `https://<tunnel-host>/api/v1/platforms/tiktok/oauth/callback` | `https://<tunnel-host>/legal/{privacy,terms,data-deletion}` |
| qa | `https://api.qa.postit.com` | `https://api.qa.postit.com/api/v1/platforms/tiktok/oauth/callback` | `https://api.qa.postit.com/legal/{privacy,terms,data-deletion}` |
| production | `https://api.postit.com` | `https://api.postit.com/api/v1/platforms/tiktok/oauth/callback` | `https://api.postit.com/legal/{privacy,terms,data-deletion}` |

Every legal page must be reachable without signing in, on a stable hostname, before a
review is submitted.

## 1. TikTok

- **Developer portal:** <https://developers.tiktok.com/> — create an app, then add **Login
  Kit** and **Content Posting API** (and **Display API** if metrics are enabled).
- **What to register:** app name, icon, description, terms of service URL, privacy policy
  URL, and the OAuth redirect URIs. Register the qa and production callbacks, plus the
  development tunnel while testing. Domain verification is not needed because postit uses
  `FILE_UPLOAD` and not `PULL_FROM_URL`.
- **Redirect URI** for platform ID `tiktok`:
  `{server.public_url}/api/v1/platforms/tiktok/oauth/callback` (qa
  `https://api.qa.postit.com/api/v1/platforms/tiktok/oauth/callback`; production
  `https://api.postit.com/api/v1/platforms/tiktok/oauth/callback`). The URI must be `https`
  and is matched exactly; review of the Login Kit redirect URI is part of app approval.
- **Event or webhook URLs:** none required for TikTok at present; verify at the start of F1.
- **Required legal URLs:** `{server.public_url}/legal/privacy`,
  `{server.public_url}/legal/terms`, and `{server.public_url}/legal/data-deletion`.
- **Scopes and products:** `user.info.basic`, `video.publish`, and `video.list` for metrics
  (verify the current scope names at the start of F1). **Direct Post only**; posting to the
  creator's TikTok inbox as a draft is not supported.
- **Posting UX rules the audit checks:** show the creator nickname, offer privacy with
  `no_default` (no pre-selected privacy), disable interaction toggles where the creator
  info forbids them, include the commercial-content and AI-generated content disclosures,
  and show the required consent text before publishing. While the app is unaudited, posts
  stay private and are limited to a few test users; the clients show that state clearly.
- **Review checklist:** submit the Content Posting API audit; provide a demo video showing
  the posting flow (the mock-backed flow in development can be recorded before F1 is built),
  a test account, the legal URLs above, the app description and screenshots, and the
  posting UX described above. Verify the current audit requirements at the start of F1.
- **Expected timeline:** reviews can take days to a few weeks; plan for weeks before F1
  starts and submit as soon as G1 is live.

## 2. Google (YouTube)

- **Developer portal:** <https://console.cloud.google.com/> — create or select a Google
  Cloud project, enable **YouTube Data API v3**, configure the **OAuth consent screen**, and
  create an **OAuth 2.0 Client ID** of type **Web application**.
- **What to register:** consent screen app name, support email, app logo, homepage, privacy
  policy URL, terms of service URL, authorized domains, and the authorized redirect URIs.
- **Redirect URI** for platform ID `youtube`:
  `{server.public_url}/api/v1/platforms/youtube/oauth/callback` (qa
  `https://api.qa.postit.com/api/v1/platforms/youtube/oauth/callback`; production
  `https://api.postit.com/api/v1/platforms/youtube/oauth/callback`). Google matches
  authorized redirect URIs exactly; `https` is required except for `localhost`, and
  wildcards, raw IP addresses, and fragments are refused.
- **Event or webhook URLs:** none.
- **Required legal URLs:** `{server.public_url}/legal/privacy`,
  `{server.public_url}/legal/terms`, and `{server.public_url}/legal/data-deletion` (the
  privacy policy URL is shown on the consent screen).
- **Scopes and products:** request offline access with a consent prompt so a refresh token
  is issued. The minimal scope is `youtube.upload` for uploads. At the start of F3, verify
  whether rescheduling, canceling, and deleting native-scheduled uploads and replying to
  comments need `youtube.force-ssl` (it is required for comment replies and
  `videos.update`/`videos.delete`); request only the scopes the phase implements.
- **Quota and limits:** the project has 10,000 quota units per day, shared by every postit
  user on the deployment. Uploads (`videos.insert`) have a separate default limit of 100 per
  day for the project; until December 2025 each one cost about 1,600 units. Check the current
  numbers in the [quota calculator](https://developers.google.com/youtube/v3/determine_quota_cost)
  and the Google Cloud console at the start of F3. If the project is in **testing**
  mode, only test users can authorize it, uploads stay private, and refresh tokens expire
  after 7 days; a published app is required for production use.
- **Review checklist:** verify the OAuth consent screen as a publishing app; supply a
  homepage, privacy policy URL, terms URL, scope justification, and if requested a demo
  video and test account. Uploads from unverified projects stay private. YouTube API
  Services compliance may also ask for the use case and legal URLs.
- **Expected timeline:** OAuth verification usually takes days to a few weeks; plan for
  weeks if a sensitive-scope review is required.

## 3. Meta (Facebook Pages, Instagram, Threads)

- **Developer portal:** <https://developers.facebook.com/> — create an app (business type)
  and add the products needed for the phases: **Facebook Login** (or Facebook Login for
  Business), **Instagram API** (professional accounts), and **Threads API**. Complete
  **Business verification** in Meta Business Suite, then submit **App Review**.
- **What to register:** app ID and secret for the platform tables, display name, app icon,
  contact email, privacy policy URL, terms of service URL, user data deletion instructions
  URL, deauthorize callback URL, and data-deletion callback URL. Attach the app to the
  business portfolio that completes verification.
- **Redirect URIs** (platform IDs `facebook`, `instagram`, `threads`):
  - `{server.public_url}/api/v1/platforms/facebook/oauth/callback`
  - `{server.public_url}/api/v1/platforms/instagram/oauth/callback`
  - `{server.public_url}/api/v1/platforms/threads/oauth/callback`

  For example in production:
  `https://api.postit.com/api/v1/platforms/facebook/oauth/callback` and the corresponding
  `instagram` and `threads` paths; use the qa API origin for qa and the tunnel origin for
  development. Meta matches valid OAuth redirect URIs exactly with strict mode on and
  requires `https` for live apps. Threads uses its own API host and its own login settings;
  record which Meta app and credentials apply to it at the start of F7.
- **Deauthorization and data-deletion callbacks** (required for App Review):
  - `{server.public_url}/api/v1/platforms/{id}/events/deauthorize`
  - `{server.public_url}/api/v1/platforms/{id}/events/data_deletion`

  Use `facebook` for the Facebook Pages app (and `instagram`/`threads` if their products
  require their own callbacks), with the qa or production API origin. The data-deletion
  instructions URL is `{server.public_url}/legal/data-deletion`; the privacy policy URL is
  `{server.public_url}/legal/privacy` and the terms URL is `{server.public_url}/legal/terms`.
- **Scopes and products** (verify current names at the start of F5, F6, and F7):
  - Facebook Pages: Page list and read access, publishing to Pages, and Page insights
    permissions (for example `pages_show_list`, `pages_read_engagement`,
    `pages_manage_posts`, and `read_insights`).
  - Instagram: professional accounts only. **Phase-start decision at F6:** Facebook Login
    (professional account linked to a Page, using F5 discovery) or Instagram API with
    Instagram Login (`graph.instagram.com`). Permissions cover basic profile, content
    publishing, comments, and insights.
  - Threads: Threads API on its own host; permissions cover basic profile, content
    publishing, replies, and insights.
- **Review checklist:** complete Business Verification (legal entity name, address, phone,
  documents); submit App Review for each permission with a use-case description and a
  screencast; provide a test account with a test Page and a professional Instagram account;
  confirm the privacy policy URL, terms URL, data-deletion instructions URL, deauthorize
  callback, and data deletion callback all answer correctly. Meta requires the app to
  handle deauthorization and data-deletion callbacks.
- **Token limits:** long-lived Meta tokens and data-access grants can expire on a fixed
  date; postit records the reconnect-by time and warns owners. Instagram has a rolling
  24-hour publishing limit per account.
- **Expected timeline:** business verification and App Review usually take days to a few
  weeks; plan for several weeks and submit as early as possible.

## 4. X

- **Developer portal:** <https://developer.x.com/> — create a project and app under the
  account's access tier (verify the current portal URL, tiers, pricing, and app limits at
  the start of F2).
- **What to register:** app name, description, website URL, callback URI, and OAuth 2.0
  user authentication settings. Choose **OAuth 2.0** with a **confidential client** (web
  app with client secret) and PKCE; postit uses the authorization code flow with
  refresh-token rotation.
- **Redirect URI** for platform ID `x`:
  `{server.public_url}/api/v1/platforms/x/oauth/callback` (qa
  `https://api.qa.postit.com/api/v1/platforms/x/oauth/callback`; production
  `https://api.postit.com/api/v1/platforms/x/oauth/callback`). X callback URLs are
  registered in advance and matched exactly.
- **Event or webhook URLs:** none.
- **Required legal URLs:** `{server.public_url}/legal/privacy`,
  `{server.public_url}/legal/terms`, and `{server.public_url}/legal/data-deletion` (provide
  them in the app description or website fields where the portal asks).
- **Scopes and products:** `tweet.read`, `tweet.write`, `users.read`, `offline.access`, and
  `media.write` (verify at the start of F2). Posts publish through the X API v2; media uses
  the v2 upload endpoints. Paid access tiers and app-level post caps apply; set the app's
  quota cap in `[platforms.x]` (for example its app quota bucket) as described in
  [configuration](configuration.md#platforms).
- **Review checklist:** X's paid access tiers generally do not use an app-review queue like
  Meta, but check the current developer agreement, app description, and display
  requirements. Have a test account ready, confirm the callback URL and website URL use
  `https`, and verify the subscription tier's rate limits and monthly post cap.
- **Expected timeline:** paid tier activation is usually minutes to a few days; plan a few
  days and recheck pricing and caps at the start of F2.

## 5. LinkedIn

- **Developer portal:** <https://www.linkedin.com/developers/> — create an app associated
  with a LinkedIn Company Page, verify the page, and add products on the **Products** tab.
  **Share on LinkedIn** is self-serve for member posting; **Community Management API** for
  organization pages requires approval.
- **What to register:** app name, logo, company page association, privacy policy URL,
  terms of service URL, auth redirect URLs, and the requested products and scopes.
- **Redirect URI** for platform ID `linkedin`:
  `{server.public_url}/api/v1/platforms/linkedin/oauth/callback` (qa
  `https://api.qa.postit.com/api/v1/platforms/linkedin/oauth/callback`; production
  `https://api.postit.com/api/v1/platforms/linkedin/oauth/callback`). LinkedIn matches
  authorized redirect URLs exactly.
- **Event or webhook URLs:** none.
- **Required legal URLs:** `{server.public_url}/legal/privacy`,
  `{server.public_url}/legal/terms`, and `{server.public_url}/legal/data-deletion`.
- **Scopes and products:** with **Share on LinkedIn**, member posting uses `openid`,
  `profile`, and `w_member_social` (verify at the start of F4). Organization pages need
  **Community Management API** approval and organization posting permissions such as
  `w_organization_social` and `r_organization_social`; comments and metrics depend on the
  granted products. Pin the LinkedIn API version through the platform table at F4 start;
  the `LinkedIn-Version` header changes on a release schedule.
- **Review checklist:** for Share on LinkedIn, complete app verification and company page
  association. For Community Management API, submit the partner/access request with a
  business use case, legal URLs, a demo video, and a test organization page; expect the
  organization-page features to remain unavailable until approval.
- **Expected timeline:** Share on LinkedIn is usually available within minutes to a few
  days after verification; Community Management API approval can take weeks. Plan for
  weeks before enabling organization pages.

## After approval

When a platform approves an app, record the status, app ID location, and date in the
tracker above, then add the credentials to `[platforms.<id>]` and restart the API and
worker so the agent picks up the configuration. Keep the legal pages live at their public
URLs for as long as the app is reviewed.
