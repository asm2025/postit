# Clean media at upload and do not keep the exact uploaded file

Photos and videos carry hidden data, such as where they were taken, and a platform may pass a file on exactly as it gets it.
postit removes this data once, when a file is uploaded, and stores only the cleaned file. We chose this over cleaning at
sending time because one place then covers every agent, including those that hand a platform a signed link to the stored
file.

## Considered Options

- **Clean when sending, in each agent.** Keeps the exact upload, but every new agent must remember to do it, and signed
  links would still serve the uncleaned file.
- **Clean only images for the platforms that ask for it.** Less work, but leaves video, GIF, and the other agents open.

## Consequences

- The removed data cannot be recovered from postit. Embedded creator names, copyright notes, and "AI-generated" marks go
  too, so disclosure of AI content relies on the post's own setting.
- A file that cannot be cleaned is refused, so there is no exception to explain.
- Accepting video needs `ffmpeg` on every server, not only for thumbnails.
