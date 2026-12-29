# Pasted images in notes, auto-end on leaving a meeting, "Identifying…" speakers

Date: 2026-12-29. Small change, three independent parts.

## Why

- Screenshots of shared slides belong with the meeting's notes.
- Recordings keep running after the call ends when you forget to press Stop.
- Lines whose speaker isn't known yet show "Others", which reads like a real person.

## 1. Pasting images into notes

- Pasting an image (a screenshot, an image copied from a browser, or a copied image file) into the notes editor, during a recording or in the library, saves it as a PNG.
  - The file goes to `<notes folder>/attachments/<meeting id>-<short random>.png`.
  - The notes get a standard Markdown line, `![](attachments/<file>.png)`, so the `.md` file stays plain and opens with images in Obsidian and other Markdown apps.
- **Decided by the user:** the picture shows right in the editor where it was pasted, not as link text.
  - In the editor each image is one attachment character, scaled to the editor's width with a maximum height of 360 pt.
  - When saving, it turns back into its Markdown line.
  - Backspace removes it, and undo works.
- Preview mode also shows the images.
- Deleting a meeting also deletes its images (files whose names start with the meeting's id).
- Deleting an image from the notes leaves the file on disk. That's safer, and undo can bring the image back.
- Non-goals: resizing or cropping images, drag and drop from Finder.

## 2. Ending the recording when you leave the meeting

- While recording, Oatnote checks every 2 s which apps are using the mic, using the same catalog of meeting apps as detection.
- Auto-end is armed once a meeting app is seen using the mic during the recording, at least 2 s after it started.
- If every armed app has let go of the mic for 3 s, a banner appears in the floating window, "Meeting ended, stopping in 15s", with a **Keep recording** button. When the countdown ends, the recording stops and is saved the normal way.
  - If an app takes the mic again, the countdown is cancelled.
  - **Keep recording** disarms auto-end until a meeting app uses the mic again.
- Muting in Teams or Zoom keeps the mic open, so muting doesn't end the recording.
- A recording started by hand with no meeting app on the mic never stops on its own.
- A new setting, "Stop recording when the meeting ends", is on by default.
- Paused recordings: the countdown still runs. Leaving the call means the meeting is over.

## 3. "Identifying…" instead of "Others"

- **Decided by the user:** while recording, an "Others" line that doesn't have a speaker yet shows "Identifying…", in muted text, until diarization gives it one.
- **Decided by the user:** lines still without a speaker when the recording stops are saved as a "Speaker N", never as "Unknown speaker" or "Identifying…".
  - My call on which N: the speaker of the nearest identified "Others" line in time (ties go to the earlier line), because short leftovers like "Interesting." are usually a reply within the same exchange.
  - If no "Others" line was identified at all, they get a new "Speaker 1" (or the next free number).
  - Renaming works as it does for any speaker.
- When speaker separation is off for that track, the label stays "Others", because the app isn't trying to identify anyone.

## Approaches considered

- Images: inline attachments in the editor (chosen by the user) versus Markdown link text with the picture shown only in Preview (simpler, but you can't see the screenshot while typing).
- Auto-end: watch for the meeting app letting go of the mic (chosen; works for any app with no setup) versus calendar end time (needs calendar access, and meetings run over) versus window titles (fragile, and needs Accessibility permission).
