# Build plan

Work in order. A milestone is finished when everything in its "done when" list has been seen working in the launched app, not only in tests.

| # | Milestone | Status |
|---|---|---|
| 0 | Setup | Done |
| 1 | Two experiments, then a decision | Done, except the open checks below. Decision: continue with Blood |
| 2 | Browse the real library | In use and approved by the user; two checks open below |
| 3 | Organize, and remember it | Built; needs the user's checks below |
| 4 | Image engine | Done |
| 5 | Edit screen | Built; needs the user's checks below |
| 6 | Presets and imports | Built; needs the user's checks below |
| 7 | Export | Built; needs the user's checks below |
| 8 | Finish | Built; needs the user's checks below |
| 9 | Depth light | Built; the user liked it |
| 10 | Portrait depth, fog, lamp | Built; needs the user's checks below |
| 11 | AI access, titles, tags, the archive | Built; needs the user's checks below |
| 12 | Search by content | Built; needs a try on the user's library |
| 13 | Duplicates, similar shots, screenshots | Built; needs a try on the user's library |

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

### Results, 29 December 2026

Blood 0.0.26, macOS 27.2.1, 120 Hz display, on battery. A real iPhone HEIC at 2500 x 1876, dragged for 30 seconds with 120 mouse events a second (with experiment code that is in commit `4e10b5f` and was then removed).

| Measure | Typical | 95% | 99% | Worst |
|---|---|---|---|---|
| Input to finished frame | 5.0 ms | 7.0 ms | 13.8 ms | 22.3 ms |
| Exposure pass alone | 1.3 ms | 1.7 ms | 1.9 ms | 5.5 ms |
| Time between new frames | 8.3 ms | 9.9 ms | 10.9 ms | 26.1 ms |

- "Finished" means the GPU is done. The display adds up to one refresh.
- Memory was 344 MB at 2.5 s and 343 MB at 30 s.
- Photos access works from the signed bundle and survived a rebuild. The user reported that everything looked right.
- Binding an IOSurface works. There are 64 external slots. `Shell.fd` with a pipe wakes the window from other threads.
- Blood stops drawing while its window is covered.

Still open: choosing "Don't Allow", and a full-size photo whose file has a rotation tag (both loads had orientation 1). Thumbnails have the right shape.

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

### Results, 29 December 2026

`scripts/run.sh -- --bench-scroll` scrolls the real library to the bottom and back for 55 seconds, reaching 1,200 points a frame. Keep the window in front.

- Time between frames: 8.3 ms typical, about 10 ms at 99%, on a 120 Hz display.
- Memory stayed between 440 and 650 MB with no upward trend.
- Of about 21,000 thumbnails loaded, none lacked a picture and 2 came out a slightly different shape.
- Reading the library takes about 0.75 s, so the Reading screen shows only briefly.
- About half the library is only in iCloud. Photos has no sharp local picture of those above a long edge of 360 to 480 pixels, so the grid asks again for a smaller one. It never downloads. Large thumbnails of those photos look softer.
- Photos gives filenames at 1.2 ms each. Milestone 3 reads them once in the background and remembers them.
- Library was compared with `screens/04` and `05` using the mockup's stock photos.

The user tried it with "Allow" and said it looks good. Still open, because the app's log shows neither happened: choosing "Don't Allow" in the real prompt, and a photo added or deleted in Photos while Safelight is open. "Limited" was only seen in a snapshot.

Not there yet, shown dimmed: stars, flags, search, Edit, Presets, Export and the info panel's buttons. "Highest rated" joins the sort menu with ratings. The connect screens show plain tiles where the mockup has a stock photo.

## 3. Organize, and remember it

Ratings, flags, favorites, Safelight albums, search, filters, empty states, and the database.

**Done when:**
- Ratings, flags, favorites and albums survive quitting and force-quitting.
- Every filter, shortcut and empty state in the product spec works.
- The Photos app shows no change at all after a full session.

### Results, 29 December 2026

Data is in `~/Library/Application Support/Safelight/Safelight.sqlite`, through Blood's own `bsqlite`. Each change is one transaction, on disk before the app goes on.

- Force-quit test with stock photos: `kill -9` while running, then SQLite's integrity check passed and a relaunch showed every rating, flag and album.
- One change takes about 15 ms to save. Changing every photo of a large library at once takes about 1.3 s, and the window waits for it.
- With all names read and saved during the scroll benchmark, frames stayed at 8.4 ms typical with single ones up to 22 ms (first 30 s; the window was covered after that).
- Favorites start from Photos and can be changed here; Photos never hears about it.
- Search ignores case and accents. Until the names are read once, about a minute after the first launch, it finds only what has been read.
- If the database can't be opened or written, a message says changes will be lost; the file is left alone.

Needs a person: rate, flag and make albums on the real library, quit, reopen, and look in Photos to see that nothing changed there.

Not in the spec, so not built: renaming or deleting a Safelight album. Double-click and the keys G, E, D, R, \\ and ⌘Z, ⌘C, ⌘V come with the screens they act on. "Edited" stays empty until milestone 5.

## 4. Image engine

The full pipeline in `image-pipeline.md`, without its interface. It takes a decoded photo and an edit record, and returns pixels. Preview, thumbnails, preset tiles and export must all use it.

**Done when:**
- All 76 cases in `fixtures/color-expected.json` pass within ±2.
- Crop, straighten, rotate and flip have their own tests, including combinations.
- A 2,500 px preview with every adjustment active renders in 16 ms or less, or the measured time is reported.

### Results, 29 December 2026

The shader is in `native/render.m`; the edit record, geometry and curve are in `src/edit.blood`.

- All 76 cases on all 15 colors are within 2.
- `fixtures/detail-expected.json` is new: the mockup's own output for a textured picture, covering noise reduction, sharpening, clarity, local shadows and highlights, a mix of settings, and crop with turns, flip and straightening. All 14 cases are within 1.
- Three stock photos drawn by both engines: never more than 1 apart without grain. Grain is random, so it was compared by eye on one photo; it looks the same.
- Every mix of quarter turn, flip and crop is checked pixel by pixel. Straightening shows no empty corners from -20 to 20 degrees.
- 2,500 px with every adjustment active: 3.5 to 5 ms typical, 6.7 ms at most, on the graphics chip of an M5 Pro. Copying the pixels out isn't counted.
- Drawing in tiles gives exactly the same pixels as in one go, for large exports.

Since milestone 5, photos opened in Edit keep more than 8 bits per channel; thumbnails use 8. 1D LUTs, added in milestone 6, are read from their own curves, not turned into a cube.

## 5. Edit screen

Everything under "Edit" in the product spec, including crop, curve, history and undo.

**Done when:**
- Each control changes the photo, undoes in one step, and survives a restart.
- Compare, Original, Zoom and the filmstrip work with a photo that has a crop and a rotation.
- Edited thumbnails update in Library.
- The screen matches `screens/07` to `10`.

### Results, 29 December 2026

State and history are in `src/editing.blood`, the screen in `src/edit_view.blood`, saving in `src/store.blood`. Photo loading is in `native/library.m`.

- 81 tests pass. They cover all 44 settings (one step, one undo, saved exactly), crop, curve, history, copy and paste, reset, and simulated mouse and keyboard input.
- In the built app with stock photos: five steps, including crop, turn and flip, were there again after a force-quit, with Undo working. Compare, Zoom, the filmstrip and Library thumbnails were checked on a photo with a crop and a rotation, and on one with a rotation tag.
- Snapshots compared by eye with screens 07, 08 and 10; also at the smallest window size. Small spacing differences remain, up to 4 points.
- A full original (up to 30 megapixels, opened at 4,096 pixels on the longer side) shows after 115 to 200 ms once it is on the Mac.
- One slider step takes 6 ms typically and 9 ms at most in the main loop, on a 22-megapixel stock photo.
- Opening a photo makes Photos report a change. Safelight reread the whole library each time; it now ignores changes that don't show.

Differences from the mockup: the panel's bottom buttons are off while cropping; the Look section's menu and Import came with milestone 6.

Open checks, for the user:
- Edit a few real photos, quit, reopen: the edits are there and Photos shows no change.
- Open a photo that is only in iCloud: a smaller version with progress, then the sharp one. The step from small to sharp ran in the test above, but nobody has looked at it.
- With no internet, such a photo should say that the original couldn't be downloaded. Not tried.

## 6. Presets and imports

The 16 built-in presets, saved presets, live tiles, strength, applying to many photos, `.cube` and `.xmp` import.

**Done when:**
- Every file in `fixtures/luts` and `fixtures/lightroom` gives the result in `fixtures/import-expected.json`.
- Applying a preset to 100 photos keeps the app responsive and undoes in one step.
- Imported looks and presets are still there after a restart, even if the original file was deleted.
- The user has tried a few of their own LUTs and Lightroom presets. The mockup's importer has only seen made-up files.

### Results, 29 December 2026

Import parsing is in `src/imports.blood`, presets and the screen's state in `src/presets.blood`, the screen in `src/presets_view.blood`. Imported color tables are stored in Safelight's own database.

- 100 tests pass. Every LUT and Lightroom fixture gives the result in `fixtures/import-expected.json`, and the built-in presets are compared with `fixtures/presets.json`.
- In the built app with stock photos: a LUT was imported in Edit and the app was force-quit. A relaunch from another folder, without the file, showed the look, its preset and the edited photo.
- Applying a preset to 100 photos and saving it takes about 17 ms, and is one undo. For every photo of a large library it takes about 0.75 s, and the window waits.
- The largest LUT size (129 steps, 58 MB as text) takes about 50 ms to read, 75 ms to save, and 160 ms to load for drawing.
- The Mac's file dialog opened with the right settings. Files were handed to the drop code by a test program, which also confirmed that macOS picks the right view; nobody has dragged a real file yet.
- An existing database gets one new column and one new table. This was tried on a copy of the user's.
- Snapshots compared by eye with screens 11 and 09, and at the smallest window size.

Choices the spec leaves open: importing one LUT while in Edit puts it on the open photo; a preset replaces all settings and the curve, but keeps the photo's look unless it brings its own; an entry in Looks changes only the look; deleting a look keeps it on photos that use it.

Open checks, for the user: a few of their own LUTs and Lightroom presets, dragging a file from Finder, and Import with the file dialog.

## 7. Export

JPEG and PNG, sized and rendered from the full-resolution original.

**Done when:**
- Exported files match the on-screen edit, are the right size, and carry an sRGB profile.
- A photo that exists only in iCloud downloads first, with progress.
- Cancelling works, and existing files are never overwritten.

### Results, 29 December 2026

State and file names are in `src/exporting.blood`, reading originals and writing files in `native/export.m`, drawing in strips in `native/render.m`.

- 108 tests pass. One writes real files and shows that an existing file is kept and the new one gets a number.
- In a test copy of the app, which starts exports by itself, with the 26 stock photos: full-size PNG and JPEG and 1080-pixel JPEG, about 1 to 2.5 s for all 26. Also with the app hidden.
- An unedited PNG export of one photo was compared with macOS's upright full-size decode, which the app draws from: no difference. macOS has a second JPEG decoder that gives slightly different pixels for some photos.
- A made-up 48-megapixel P3 HEIC with a rotation tag came out upright at 6048 by 8064, with an sRGB profile and its capture date and time zone, without location or camera data. An edited 1080-pixel export from it differs by 1.1% on average from one made from a 4,096-pixel copy, the size Edit shows; the test picture is a fine pattern.
- That photo, a 20,000-pixel panorama and a transparent PNG in one run used up to 1.7 GB of memory.
- Cancelling and quitting partway left only complete files. A full disk, a folder without write access and a HEIC that can't be decoded each give their own message.
- The save panel and the folder dialog opened with the right title, name and folder, and exporting to the chosen place worked. A test program pressed Export.
- Snapshots compared by eye with screen 12.

Choices the spec leaves open: one photo uses a save panel, several a folder dialog; choosing Replace in the save panel still keeps the old file and numbers the new one; only the capture date is kept; the longest edge is at most 16,384 pixels; Edit exports only the open photo; a preset that is only previewed isn't exported.

Known: a JPEG that is cut off partway is exported with the missing part gray, without a message. One test launch, right after a build, printed nothing and saved nothing; eight more like it were fine, and the cause is unknown.

Open checks, for the user:
- Export a few real photos and compare them with the screen. No export from the real library has been run.
- Export a photo that is only in iCloud: it should download first, with progress. Not tried.
- Show in Finder. Not tried.

## 8. Finish

- VoiceOver labels and full keyboard use.
- Behaviour with no photos, limited access, access removed while running, a full disk, and no network.
- App icon, menu bar with standard Mac menus, About window.
- A list of known gaps for the user.

### Results, 29 December 2026

Keyboard, VoiceOver and menu logic is in `src/reach.blood`, the menu bar and access changes in `native/safelight.m`. `scripts/icon.swift` draws the icon.

- 120 tests pass. They Tab through every screen and fail when a stop has no name or no focus ring, reach every section of the Edit panel, and use the menus, curve, crop and sliders by keyboard only.
- In a test copy of the app with stock photos: real Tab key events moved the ring and scrolled the Edit panel. The tree macOS hands to VoiceOver had a name for each control and a value for each slider. A menu command rated a photo, and the About window opened. Nobody has listened to it with VoiceOver yet.
- No photos: the library says so, and Edit, Presets and Export are off.
- Access removed while running: faked in the test copy, in the middle of an edit. The app went to the "can't see your photos" screen, and came back with the edit when access returned. The real switch in System Settings was not tried; macOS may quit the app itself.
- Can't save: tried with a database that can't be opened, not with a full disk (exporting to a full disk was tried in milestone 7). The app says it can't save. Changes that failed are now kept and written with the next one that works; before, the warning went away while they were still unsaved.
- No network: Edit and export have messages for an original that can't be downloaded. Not tried offline.
- Scroll benchmark with 30,000 stock photos: 8.3 to 9.0 ms typical, single frames up to 27 ms. The window was covered, so this run doesn't count as a measurement.

Choices the spec leaves open: a photo and its stars are one Tab stop, rated with 0 to 5; the curve takes Space for the next point and Return for a new one; Shift and the arrow keys resize a crop or move a zoomed photo; renaming and deleting a preset are also in the Presets menu.

Open checks, for the user:
- Use the app with VoiceOver for a few minutes.
- Turn Photos access off in System Settings while Safelight is open, then on again.
- Open and export an iCloud-only photo with Wi-Fi off.

## 9. Depth light

Added at the user's request after milestone 8: light the near and far parts of a photo separately. The model, and shipping it in the app, were agreed with the user.

**Done when:** six sliders in Edit work like the others (undo, presets, copy and paste, thumbnails, export), the photo never leaves the Mac, and the window doesn't freeze while a map is made.

### Results, 29 December 2026

- 124 tests pass, four of them new. One runs the real model on a drawn field and sky: near and far change separately, Reach works at both ends, and half size gives the same picture.
- Close-ups of six stock photos were compared by eye, three of them also enlarged to 6,000 pixels: no bright outlines, and white skies stay white. Those three have no real fine detail at that size.
- A map takes about 30 to 40 ms on an M5 Pro, on another thread; up to 180 ms was seen. macOS prepares the model the first time a new build uses it, about 4 seconds; after that it loads in under a second, once per launch. The photo is shown without the light until then, with a message. Snapshots of the real app show the message, the light in Edit, and thumbnails with it. A 2,000-pixel drawing takes under 1 ms.
- The 18 MB version of the model replaces the 48 MB one: finished pictures differed by 0.1 to 1.6 steps of 255 on average. The app is now 26 MB.

Open checks, for the user: a few real photos, full-size and with people; an export next to the screen.

## 10. Portrait depth, fog and a lamp

**Done when:** a photo that comes with depth uses it; fog thickens with distance; a lamp can be dragged around the photo and lights what faces it. All work with undo, presets, copy and paste, thumbnails and export.

### Results, 29 December 2026

- 126 tests pass, two of them new: fog and lamp on a drawn scene, and dragging the lamp on a turned, flipped, tilted and cropped photo.
- Saved depth: tried with made-up HEIC photos that hold a depth map, upright and with a rotation tag. The light fell on the right spot in both. **Not tried with a real iPhone photo.**
- Fog on three stock photos and the lamp on six were judged by eye, and the lamp's formula changed until outlines, lit skies and hard shadow edges were gone. Very faint arcs remain in the shadow on the cat photo, seen only close up.
- In the real app: snapshots of both sections, with the lamp's ring on the photo. Four fog snapshots in a row were identical.
- The lamp takes about 1 ms for a 1-megapixel drawing on an M5 Pro; fog next to nothing.

Open checks, for the user: a real Portrait photo; dragging the lamp; an export next to the screen.

Not done: correcting the map by hand, more than one lamp, choosing the model over the saved depth.

## 11. AI access, titles, tags and the archive

**Done when:** an AI app connected over MCP can find, view, rename, rate, tag, archive, put in albums and edit photos in the open app; the user sees and can undo what it did; it is off by default.

### Results, 29 December 2026

- 134 tests pass, eight of them new.
- `scripts/check-mcp.py` drives the real helper and app with stock photos: 62 checks pass, among them refusals, two connections at once, an app that hangs up early, and a restart.

**Not tried:** the user's own library through MCP, photos that are only in iCloud, the helper opening a closed Safelight, and a real AI app.

Open checks, for the user: connect Claude Code; ask it to tag and edit a few photos, then undo; ask something with Safelight closed.

Added after: deleting archived photos, through Recently Deleted. The rules around it have a unit test. **Not tried:** the deletion itself, which needs a real library; open check for the user: delete one unwanted photo, then recover it.

## 12. Search by content

Photos are found by what is in them, with MobileCLIP-S2 on this Mac. `native/search.m` runs the model, `src/sight.blood` does the rest: words to numbers, matching and ranking. Results are in the `seen` table under the model's name, so that another model, such as one that grades photos, can keep its own next to them.

- The model is 200 MB and isn't in git. `scripts/get-search-model.sh` downloads it, checks it against `native/search-model.sha256` and compiles it; `run.sh` calls that when it is missing. Its license is in `native/Search-LICENSE.txt`: this version may be used and passed on, Apple's newer ones are for research only.
- A photo matches at 0.20 or more and at most 0.09 below the best. This was set on 26 stock photos and may need tuning on a real library.
- Measured with tens of thousands of copies of the stock photos: about 540 a second with 6 workers, 240 MB of memory, 9 ms a search, 30 MB in the database.
- `MLFeatureValue`'s own cropping sets up the graphics chip for every picture; drawing it ourselves was over three times as fast and stopped memory from growing.

**Not tried:** the user's own library, photos only in iCloud, and slowing down on a Mac that is really hot (the rule itself has a test).

## 13. Duplicates

`src/twins.blood` compares a 24 by 24 gray version of every photo, made in the same pass as search and kept in the `seen` table as `print-24`. Libraries looked at before this get one more pass.

- Copies are at most 1.5 shades apart on average and 10 in any one place. On the stock photos, copies down to 480 pixels stayed under 1.2 and 8; a frame moved by half a percent reached 20, and pages of different text at least 26.
- A large library takes 0.1 seconds to compare.
- Very plain pictures, such as a blank page, are never called copies.
- Similar shots use the search model: 0.88 alike to the shot before, 0.82 to the first of the set, at most 60 seconds after the one before. Moved and closer versions of the stock photos score 0.87 and more, different scenes up to 0.79. Set on made-up retakes, not real bursts, so it may need tuning.
- Accidental screenshots are told by the search model, which compares each with 4 descriptions of lock and home screens and 11 of others, or by being blank. Set on 44 drawn phone screens (20 accidental), not real ones: the 18 lock and home screens are ahead by 0.02 or more, all others behind. Other accidents, such as a half-scrolled page, aren't recognized.
- Two screenshots that differ in a few small letters, such as two receipts of the same layout, can count as copies under Duplicates.
- Photos shows apps only the chosen frame of a camera burst, so its other frames don't appear.
- Core ML sometimes throws "Failed to add operation to E5 stream" on the graphics chip when the Mac is busy just after a build. That crashed a test, and could have crashed the app. Both models now try once more without the graphics chip. The cause wasn't found; the second try was tested by forcing the error.

**Not tried:** the user's own library.

### Known gaps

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

## Decisions already made

- For the user's own Mac. No App Store, accounts, sync or cloud.
- Originals and Photos data are never modified, except that the user can move archived photos to Recently Deleted.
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
