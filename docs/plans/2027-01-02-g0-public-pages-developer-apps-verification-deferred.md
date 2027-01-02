# G0 verification deferred

Human checks that wait for G1 and block no merge. Each needs the public deployment, live
domain, or operator account access that G0 does not have.

## 1. Operator edits and legally reviews the legal templates

- **Item:** copy `docs/legal/{privacy,terms,data-deletion}.md` to the host directory
  outside the checkout, replace every `[OPERATOR NAME]`, `[CONTACT EMAIL]`,
  `[POSTAL ADDRESS]`, `[EFFECTIVE DATE]`, `[HOSTING PROVIDER NAME]`, and every other
  `[...]` placeholder, have the text checked for the operator's jurisdiction, and publish with the
  `POSTIT_LEGAL_*` variables.
- **Why an agent cannot do it:** needs the operator's legal identity, contact details,
  hosting provider, jurisdiction, and a human legal review; placeholders must not be
  invented by an agent.
- **Trigger:** G1, before the deployment is public.

## 2. Legal pages answer 200 on the public URL, signed out, from outside the host

- **Item:** from a network outside the host, check
  `https://{server.public_url}/legal/privacy`, `/legal/terms`, and `/legal/data-deletion`
  return `200` over HTTPS signed out, with readable light and dark rendering and the cache
  headers; confirm the reverse proxy routes `/legal/*` to the API port and that the web
  app opens each page in a new tab.
- **Why an agent cannot do it:** needs the deployed public domain, TLS certificate, DNS,
  reverse proxy, and an outside network.
- **Trigger:** G1, once the domain serves HTTPS.

## 3. Register the TikTok developer app and request its audit

- **Item:** follow `docs/developer-apps.md` section 1 to register the TikTok app with the
  public legal URLs and callback URLs, submit the Content Posting API audit (using the
  mock-backed demo flow until F1 is ready), and record the status, app ID location, and
  date in the status tracker.
- **Why an agent cannot do it:** needs the TikTok developer account, the public URL from
  check 2, submission of a real audit, and the operator's acceptance of TikTok's terms.
- **Trigger:** G1, right after check 2.
