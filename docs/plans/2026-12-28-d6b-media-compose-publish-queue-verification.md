# D6b verification (human checks)

Checks only a person can do, because they need a real Android or iOS device or emulator, the development
stack, and a person to judge the screens. Each entry says why an agent cannot do it and when it is due.

## 1. Android uploads resume, survive restarts, and keep GIFs animated

- **Item:** on an Android device or emulator against the development stack (`cargo dev` or the development
  compose stack with the mock agent), capture a photo with the camera and pick a large file from
  gallery and files. Turn on airplane mode mid-upload, turn it back off, and confirm the upload resumes and
  completes. Force-stop the app mid-upload, relaunch, and confirm Resume finishes the same session. With
  "Don't keep activities" on in the developer options, take a photo with the camera and confirm it is
  still added. Upload an animated GIF from the gallery and confirm it stays animated.
- **Why an agent cannot do it:** it needs an Android device or emulator, real camera and photo-picker
  behavior, airplane-mode network loss, process death, and activity recreation; the widget tests fake the
  picker and the network.
- **Trigger:** before merging D6b.

- **Pixel_API_35, 2026-12-29.** Built and installed the development debug APK against the native mock stack. All 780 Flutter tests passed. Selected an animated GIF through the Android photo gallery. The stored original matched the source SHA-256 and retained all 16 frames. With Android's `always_finish_activities` setting at 1, took and accepted a camera photo. The app returned to Media library and the JPEG finished uploading (71,968 bytes). Reset the setting to 0. Activity destruction itself was not confirmed in the event log.
- **Interruption check.** Selected a 45,276,930-byte MP4 through Pick file. Airplane mode with Wi-Fi off interrupted a chunk at 16 MB committed. After reconnecting, **Retry** continued the same session to 32 MB. Force-stopped the app and relaunched. The paused row showed **0 B / 45 MB** until **Retry** (the label used for Resume) read the server offset and continued at 32 MB. The next PUT returned 422 during the camera test and the app showed a connection error.

- **Recovery passed.** With Media library in the foreground, **Retry** fetched the offset again and finished the same upload (HEAD, PUT and complete all HTTP 200). The queue said Done and the video tile showed 00:36. The development database confirmed all three assets were ready and the GIF was marked animated. The large video came from Files. The gallery test used the small GIF.

- **Restored progress fixed 2026-12-29.** Store the last acknowledged offset and show it while the queue is paused. Retry still checks HEAD before sending data. The Flutter restart test restored 4 of 10 bytes without network traffic and resumed from byte 4. Older sessions without an offset still load. The original device run predates this fix.
- **Resolved 2027-01-01 on Pixel_API_35 (`af2abd37`).** Uploaded a 35,028,084-byte MP4 (`verify_resume.mp4`) and force-stopped `io.github.asm2025.postit.dev` mid-chunk-2 after chunk 1 (16 MB) committed. On relaunch, Media library immediately showed **Paused**, `46%`, and **16 MB / 35 MB** before tapping **Retry**. Tapping **Retry** resumed and finished the same upload (**Done**, `35 MB / 35 MB`, `00:20` tile).

## 2. Android compose, dry run, scheduled live publish, and a publish delegate

- **Item:** from the Android build, compose a post with media and tags to the mock account, run a dry run,
  schedule a live post 2 minutes ahead with confirmation, watch it move from Home "Up next" / Queue to
  History with a remote link. Then switch to a `publish` delegate workspace and publish live there too.
- **Why an agent cannot do it:** it needs the live development stack and a real Android build, plus a
  person to complete the confirmation and observe the scheduled transition; the widget tests fake the API.
- **Trigger:** before merging D6b.

- **Partial check 2026-12-29 on Pixel_API_35.** Composed a post with the camera photo and the test tag for one Mock account. Enabled **Test run: nothing is posted** and tapped **Run a test**. History showed Published with a Test run badge. Job detail showed Test run done. Verified one media attachment, the tag, platform `mock`, `dry_run=true` and delivery state `simulated` in development. No active publish delegation was available.

- **Owner scheduling passed 2026-12-29.** With explicit confirmation, scheduled the same Android draft at 12:28 for 12:30 Africa/Cairo on the single development Mock account `e2e-cal-my77ebz1`. Home Up next and Queue showed Scheduled. History then showed Published separately from the earlier test run. Job detail showed Published and **See it on the platform**. The database confirmed exactly one live Mock delivery with a remote URL for job `01a2c157-b8ea-773b-8767-dc51d243433b`. The delegate check remains open.
- **Resolved 2027-01-01 on Pixel_API_35 (`af2abd37`).** Granted `member@postit.com` `publish` access on `admin@postit.com`'s workspace, switched to that workspace on Android, composed `"D6b publish delegate live check"` targeting `e2e-cal-my77ebz1`, ticked `"I understand this publishes for real to 1 account."`, and tapped **Publish now**. History and Job detail showed **Published**, **Started by You**, and **See it on the platform**. Postgres confirmed job `01a2d107-b6b0-7235-a48f-d776f9b9d922` (`owner_id=admin`, `created_by=member`, `dry_run=false`, `status=published`, delivery `state=published`, `remote_url=https://mock.test/posts/mock-post-1`). Removed the temporary delegation afterward.

## 3. Walk every D6b screen in light and dark on a phone and wide

- **Item:** look at every D6b screen (Home Up next/Needs you, Media library, Brand profile, Campaigns,
  Drafts, Composer, Target picker, Publish sheet, Queue, History, Job detail) in light and dark on a phone
  and at 600 px or wider. Check text contrast, 48 px touch targets, overflow, and right-to-left mirroring.
- **Why an agent cannot do it:** it needs a person to judge the visual result on a real device or emulator
  at both widths and in both themes; the widget tests check behavior and keys, not appearance.
- **Trigger:** before merging D6b.

- **Partial check 2026-12-29.** Temporary Flutter fixtures rendered 96 views across the listed screens, with Up next and Needs you separately, at 360 and 640 logical pixels, light and dark, LTR and forced RTL. The rail, tabs, actions and forms mirrored. No Flutter overflow or Android 48 px tap-target warnings. The fixture used Sora as a substitute for the system body font. Contrast checks flagged the known 3.68:1 white-on-pink exception and small labels including Campaign, Due and storage usage. Review these on-device. The full device walkthrough remains open.
- **Device findings.** On light Home the Android status icons were white against the pale background. In Media library the used and unused portions of the progress bars were hard to distinguish. At 16 MB of 45 MB the filled portion was #DF528A and the track #C2457F. The numeric progress was readable.

- **Overflow found 2026-12-29.** On the 720 × 1550 Pixel at 280 dpi (about 411 logical pixels wide), open New post → Add media after uploading a camera photo. In Choose media, the long, automatically generated JPEG filename wrapped under the thumbnail and Flutter reported **BOTTOM OVERFLOWED BY 18 PIXELS**. The photo could still be selected. The shorter GIF and video names fit.

- **Pixel walkthrough.** At 640 logical pixels, checked Queue, History, Media library, Campaigns and Brand profile in both themes. The side rail and fields fit. Queue was still loading in the dark capture. The light view showed three scheduled jobs. Also checked dark Home and Job detail. Campaign, Due and storage usage were legible in the sampled device views. At phone width, checked light Home, Media library, Drafts, Composer, Choose accounts, Publish, History and dark Job detail. The device ran English LTR.
- **Layout detail.** The picker uses a 0.8 grid tile aspect ratio, compared with 0.62 in Media library. Both render a square thumbnail followed by the unrestricted filename in `MediaThumb`. Include a long camera filename when rechecking the picker.

- **Fixes rechecked 2026-12-29.** On the rebuilt Pixel debug app, light Home had dark status icons after login. Choose media showed the same selected camera filename on two lines with an ellipsis and no overflow. Media library showed a thin filled segment for 45 MB of 21 GB against a pale track. Both themes passed the 3:1 progress-to-track contrast test. Flutter analysis, formatting and all 784 tests passed.

- **Partial Android recheck 2027-01-02 (`432efbdd`).** At 390 × 820 in light LTR and forced RTL the Android 15 test package rendered Home, Media library, Brand profile, Campaigns, Drafts, Composer, Queue, History and Job detail with sample data. The phone tabs and form controls mirrored. The wide light RTL retry showed both Up next and Needs you with sample jobs and the rail on the right. No live job was created.
- **Still open.** Android recorded SIGSEGV on the raster thread during dark phone RTL. A software-rendered retry stopped on an input focus timeout. The remaining dark and wide device checks, including the target picker and Publish sheet, are incomplete. These failures occurred in a separate test package and have not been reproduced in the regular app.
- **Widget coverage.** Temporary fixtures checked 27 views across D6a, D6b and D6c-1 at 390 and 640 logical pixels, both themes and both directions. All 16 scenarios passed with no Android 48 px target warnings, including opening the target picker and Publish sheet. The separate mobile UI, state and data suite passed all 1,504 tests.

## 4. iOS HEIC pick and camera permissions

**Deferred 2026-12-31** at the maintainer's request, because no Mac is available. The
[check](2026-12-28-d6b-media-compose-publish-queue-verification-deferred.md) is in the deferred file.
