# Notes

What the code and the git history don't show. Progress is in git.

## Known gaps

From Blood 0.0.26:
- VoiceOver calls sliders buttons. It reads their value, but its own adjust commands don't work; the arrow keys do.
- The focus ring is white and 1.5 points thick, not the design's 2-point accent ring.
- Reduce Motion is read when the app starts, not while it runs.

In Safelight:
- The lamp guesses shapes from a rough map. Shadows can fall in the wrong place, and thumbnails of Portrait photos can differ slightly from Edit.
- Depth is an estimate. Glass, mirrors, and thin branches or hair against a bright sky can be lit wrongly at strong settings.
- Changing every photo of a large library at once freezes the window for 0.75 to 1.3 seconds.
- A JPEG that is cut off partway is exported with the missing part gray, without a message.
- Search by content guesses. It can miss things or show wrong matches, doesn't know people by name, and reads text in photos poorly. A photo changed in Apple Photos isn't looked at again.
- Place names aren't shown. Looking them up would send locations off the Mac.
- Safelight albums can't be renamed or deleted. Undo removes an album an AI app made.
- Edits can't be moved to another Mac, and there is no backup besides that of the Mac itself.
- Similar shots and accidental screenshots were set on made-up pictures, not real bursts or screenshots, and may need tuning. The numbers are in `src/twins.blood` and `src/sight.blood`.
- Two screenshots that differ in a few small letters, such as two receipts of the same layout, can count as copies under Duplicates.
- Photos shows apps only the chosen frame of a camera burst, so its other frames don't appear.
- Core ML sometimes throws "Failed to add operation to E5 stream" when the Mac is busy just after a build. Both models then try once more without the graphics chip. The cause wasn't found.
- Repair guesses what was behind. It is good on ground, water, sky, walls and wood, and can leave a smudge where a thing stood before a skyline or a busy scene. Undo, then brush again a little wider. Things that fill most of the photo, such as a car in a street, don't come out well.
- Repair was tried on 11 full-size stock photos, at the 4,096 pixels Edit works with. The first one after opening the tool takes about a second longer.
- Other models for Repair were tried on the same photos in December 2026. MI-GAN (small) was worse. Stable Diffusion XL was better on hard scenes but takes about 15 seconds, 7 GB to download and up to 14 GB of memory, and now and then puts in things that weren't there. Left out for now; it could become a second button.
- Changing a photo in Apple Photos after repairing it in Safelight leaves the patches where they were.
- Never tried: deleting archived photos for real, photos that are only in iCloud, and a Mac that is really hot.

The model that removes things, LaMa, is under the Apache License 2.0 (`native/Repair-LICENSE.txt`), which allows any use.

The search model's license (`native/Search-LICENSE.txt`) allows using and passing on this version. Apple's newer ones are for research only.

## Decisions

- Repairs belong to one photo, like its crop: copying, pasting and presets leave them out, and an AI app can't add or remove them.
- For the user's own Mac. No App Store, accounts, sync or cloud.
- Originals and Photos data are never modified, except that the user can move archived photos to Recently Deleted.
- Out of scope for now: video, masks and local adjustments, lens corrections, Lightroom catalogs, camera RAW controls. A RAW photo can be shown and edited as the rendered image Photos supplies.

## Defaults the user can still change

Go ahead with the default if there's no answer, and mention it when it becomes visible.

| Question | Default |
|---|---|
| Start from the photo as edited in Photos, or the untouched original? | As edited in Photos |
| Can Photos albums be changed inside Safelight? | No. They are shown as they are; Safelight albums are separate and editable |
| Are favorites taken from Photos? | Yes, the first time a photo is seen. Later changes in either app stay separate |
| Where do exports go? | Ask with a save panel; remember the last folder |
| What happens to edits when a photo is deleted from Photos? | Kept, but hidden, in case it comes back |
