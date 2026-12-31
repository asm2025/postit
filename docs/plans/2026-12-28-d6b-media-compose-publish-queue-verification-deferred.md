# D6b verification deferred

The maintainer deferred entry 4 of the [D6b verification checklist](2026-12-28-d6b-media-compose-publish-queue-verification.md) on 2026-12-31,
because no Mac is available. It blocks no merge.

## 4. iOS HEIC pick and camera permissions

- **Item:** on an iOS device or simulator, pick a HEIC photo from the library and confirm it uploads as
  JPEG without `415 unsupported_media_type`, and capture a photo/video with the camera, verifying the
  `Info.plist` prompts.
- **Why an agent cannot do it:** it needs a Mac with Xcode and an iOS device or simulator; the widget tests
  never exercise iOS image transcoding or permission prompts.
- **Trigger:** when a Mac with Xcode is available.
