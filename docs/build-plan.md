# Build plan

Work in order. A milestone is finished when everything in its "done when" list has been seen working in the launched app, not only in tests.

| # | Milestone | Status |
|---|---|---|
| 0 | Setup | Not started |
| 1 | Two experiments, then a decision | Not started |
| 2 | Browse the real library | Not started |
| 3 | Organize, and remember it | Not started |
| 4 | Image engine | Not started |
| 5 | Edit screen | Not started |
| 6 | Presets and imports | Not started |
| 7 | Export | Not started |
| 8 | Finish | Not started |

## 0. Setup

- Ask, then install Blood. Pin the version.
- Offer to create a git repository.
- Make the smallest Blood UI window, and a script that builds, packages, signs and launches it as `Safelight.app` (see "App bundle" in `blood-notes.md`).

**Done when:** one command builds and opens a signed `.app` showing an empty dark window, and `blood test` runs one passing test.

## 1. Two experiments, then a decision

Throwaway code is fine. The goal is to find out, not to build.

**1a. One real photo.** From the bundled app, ask for Photos access, count the images, fetch the newest one through PhotoKit and show it.

**1b. Live editing.** Take one photo decoded to about 2,500 pixels on its long edge. Run a Metal pass that applies exposure only, show the result in a Blood window, and drive it from a slider.

**Done when:**
- The Photos prompt appears, naming Safelight, and still doesn't reappear after a rebuild and relaunch.
- "Don't Allow" produces a readable state, not a crash.
- A real photo is shown the right way up, with colors matching Photos. Try a HEIC from an iPhone.
- Dragging the slider updates the photo smoothly. Target: 16 ms or less from input to new frame at 2,500 px; report the measured time.
- Memory stays flat after dragging for 30 seconds.

**Decision point: stop and report.** If both work, recommend continuing. If one doesn't, explain the exact blocker and let the user choose:

| Option | Keeps | Costs |
|---|---|---|
| A. Blood app with a slightly larger Objective-C layer | Nearly everything in Blood | More native code to maintain |
| B. Blood app plus a small Swift helper process for Photos | UI and logic in Blood | Two programs passing images between them |
| C. Swift interface with a Blood core for edits, presets and imports | A dependable Mac interface | Most visible code isn't Blood |
| D. Report it to the Blood project and wait | The original goal | No date |

Try A before proposing the others.

## 2. Browse the real library

Connect screens, sidebar, grid, sort, thumbnail size, selection, keyboard movement, info panel.

- Read-only list of Photos albums, and all images. Leave out videos.
- Load thumbnails for what's visible plus a margin, and cancel requests that scroll away.
- Mind Blood's limit of 256 uploaded images (`blood-notes.md`).

**Done when:**
- All connect states in the product spec work with the real prompt.
- The grid scrolls smoothly over the user's whole library, and memory levels off.
- Photos stored only in iCloud show a thumbnail and don't block anything.
- A photo added or deleted in Photos shows up in Safelight without a restart.
- Library matches `screens/04-library.jpg` and `05-library-multi.jpg` at 1360 × 840.

## 3. Organize, and remember it

Ratings, flags, favorites, Safelight albums, search, filters, empty states, and the database.

**Done when:**
- Ratings, flags, favorites and albums survive quitting and force-quitting.
- Every filter, shortcut and empty state in the product spec works.
- The Photos app shows no change at all after a full session.

## 4. Image engine

The full pipeline in `image-pipeline.md`, without its interface. It takes a decoded photo and an edit record, and returns pixels. Preview, thumbnails, preset tiles and export must all use it.

**Done when:**
- All 76 cases in `fixtures/color-expected.json` pass within ±2.
- Crop, straighten, rotate and flip have their own tests, including combinations.
- A 2,500 px preview with every adjustment active renders in 16 ms or less, or the measured time is reported.

## 5. Edit screen

Everything under "Edit" in the product spec, including crop, curve, history and undo.

**Done when:**
- Each control changes the photo, undoes in one step, and survives a restart.
- Compare, Original, Zoom and the filmstrip work with a photo that has a crop and a rotation.
- Edited thumbnails update in Library.
- The screen matches `screens/07` to `10`.

## 6. Presets and imports

The 16 built-in presets, saved presets, live tiles, strength, applying to many photos, `.cube` and `.xmp` import.

**Done when:**
- Every file in `fixtures/luts` and `fixtures/lightroom` gives the result in `fixtures/import-expected.json`.
- Applying a preset to 100 photos keeps the app responsive and undoes in one step.
- Imported looks and presets are still there after a restart, even if the original file was deleted.
- The user has tried a few of their own LUTs and Lightroom presets. The mockup's importer has only seen made-up files.

## 7. Export

JPEG and PNG, sized and rendered from the full-resolution original.

**Done when:**
- Exported files match the on-screen edit, are the right size, and carry an sRGB profile.
- A photo that exists only in iCloud downloads first, with progress.
- Cancelling works, and existing files are never overwritten.

## 8. Finish

- VoiceOver labels and full keyboard use.
- Behaviour with no photos, limited access, access removed while running, a full disk, and no network.
- App icon, menu bar with standard Mac menus, About window.
- A list of known gaps for the user.

## Decisions already made

- For the user's own Mac. No App Store, accounts, sync or cloud.
- Originals and Photos data are never modified.
- Out of scope for now: video, masks and local adjustments, healing, lens corrections, Lightroom catalogs, camera RAW controls. A RAW photo can be shown and edited as the rendered image Photos supplies.

## Defaults to confirm with the user

Go ahead with the default if there's no answer, and mention it when it becomes visible.

| Question | Default |
|---|---|
| Start from the photo as edited in Photos, or the untouched original? | As edited in Photos |
| Can Photos albums be changed inside Safelight? | No. They are shown as they are; Safelight albums are separate and editable |
| Are favorites taken from Photos? | Yes, the first time a photo is seen. Later changes in either app stay separate |
| Where do exports go? | Ask with a save panel; remember the last folder |
| What happens to edits when a photo is deleted from Photos? | Kept, but hidden, in case it comes back |
