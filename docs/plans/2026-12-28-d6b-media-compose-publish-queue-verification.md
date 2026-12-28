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

## 2. Android compose, dry run, scheduled live publish, and a publish delegate

- **Item:** from the Android build, compose a post with media and tags to the mock account, run a dry run,
  schedule a live post 2 minutes ahead with confirmation, watch it move from Home "Up next" / Queue to
  History with a remote link. Then switch to a `publish` delegate workspace and publish live there too.
- **Why an agent cannot do it:** it needs the live development stack and a real Android build, plus a
  person to complete the confirmation and observe the scheduled transition; the widget tests fake the API.
- **Trigger:** before merging D6b.

## 3. Walk every D6b screen in light and dark on a phone and wide

- **Item:** look at every D6b screen (Home Up next/Needs you, Media library, Brand profile, Campaigns,
  Drafts, Composer, Target picker, Publish sheet, Queue, History, Job detail) in light and dark on a phone
  and at 600 px or wider. Check text contrast, 48 px touch targets, overflow, and right-to-left mirroring.
- **Why an agent cannot do it:** it needs a person to judge the visual result on a real device or emulator
  at both widths and in both themes; the widget tests check behavior and keys, not appearance.
- **Trigger:** before merging D6b.

## 4. iOS HEIC pick and camera permissions

- **Item:** on an iOS device or simulator, pick a HEIC photo from the library and confirm it uploads as
  JPEG without `415 unsupported_media_type`, and capture a photo/video with the camera, verifying the
  `Info.plist` prompts.
- **Why an agent cannot do it:** it needs a Mac with Xcode and an iOS device or simulator; the widget tests
  never exercise iOS image transcoding or permission prompts.
- **Trigger:** when a Mac is available, D6d at the latest.
