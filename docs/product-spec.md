# Product spec

What each screen does. Pictures are in `screens/`; sizes and colors are in `design.md`. Text in quotes is the exact wording to use.

## What the mockup fakes

| In the mockup | In the app |
|---|---|
| Permission box and progress bar are drawn by the page | The real macOS prompt, and real progress |
| 26 stock photos with invented titles, dates, places, ratings | The user's library. Names are filenames; places are hidden at first (see `blood-notes.md`) |
| Every album can be changed | Photos albums can't; Safelight albums can |
| Everything resets on reload | Everything is saved as it happens |
| Exports come from copies up to 1300 px | Exports come from the full-size original |
| Downloads through the browser | A save panel |

## Data

Each photo is identified by its Photos `localIdentifier`. Safelight stores, in its own database: rating 0–5, flag (pick, none, reject), favorite, its current edit, its edit history and position, Safelight albums and members, user presets, imported looks (the table itself, not a path to the file), and window preferences. Write each change when it's made; there is no Save command.

History can grow, so keep the latest 200 steps per photo. "Edited" means the edit differs from the default, ignoring the remembered preset name and strength.

## Connect (`00`–`03`)

1. **Intro.** "Edit the photos you already have." Button "Connect Apple Photos" shows the macOS prompt.
2. **Reading.** "Reading your library", a progress bar, "10 of 26 photos, 4 albums", Cancel returns to the intro. Skip this screen when it takes under half a second.
3. **Denied.** "Safelight can't see your photos yet." with three steps to System Settings › Privacy & Security › Photos. "Try again" checks again. Add a button that opens that settings pane.
4. **Limited access** isn't in the mockup. Show the allowed photos, with a quiet line above the grid: "Showing only the photos you allowed", and a button to the settings pane.

On later launches with access granted, go straight to Library.

## Top bar

Name, a Library / Edit / Presets switch in the center, then search (Library only), keyboard shortcuts, Export. In Library a button on the left hides the sidebar.

## Library (`04`–`06`)

**Sidebar.** Library: All photos, Favorites, Edited, Picks, Rejected, Duplicates, Similar shots, Screenshots, Archived. Albums: each with its count, then New album. Tags: each with its count, once there are any. Add a heading or icon that separates Photos albums from Safelight albums.

**New album.** Asks "Album name". Empty: "Enter a name to save it." Taken, ignoring case: "You already have an album with that name." The new album opens.

**Bar.** Title and count, then: minimum stars (clicking the active one clears it), flag (Any flag, Picks, Unflagged, Rejected), sort (Newest first, Oldest first, Highest rated, Name), thumbnail size 120–380, starting at 210. The search matches names, titles, albums and tags, and what is in the picture.

**Search by content.** Typing "dog on a beach" finds photos that look like it. Matches by name, title, album or tag come first, then by picture, best match first whatever the sort. It works on the Mac itself, in English, from 3 letters. Safelight looks at each photo once, newest first, in the background; the sidebar shows how far it is, with Pause and Resume. It uses fewer processor cores when the Mac is warm or in Low Power Mode, and stops while it is very hot. It never downloads from iCloud; a photo with no picture on the Mac is tried again the next time Safelight opens. AI apps can use the same search (`looks_like` in `find_photos`).

**Grid.** Justified rows; photos are never cropped. The size slider sets the target row height. Below each photo: clickable stars (clicking the current rating clears it) and small marks for favorite, edited and flag. Rejected photos are at 40% opacity. The last row keeps its natural size.

**Selection**
- Click selects one. ⌘-click or the round check button toggles. ⇧-click selects from the active photo to the clicked one.
- One photo is always the active one; with several selected it has an extra white ring.
- At least one photo stays selected. Double-click opens Edit.
- Selection stays when filters change, even if a selected photo is hidden.

**Archive.** `A`, a button, or the Photo menu. Archived photos show only under Archived and are in no other count. The next photo is selected, and the message has Undo. Nothing changes in Photos.

**Duplicates.** The same picture saved more than once, also when a copy is smaller, was saved again or has another file type. Each set gets its own row, newest set first. The one to keep comes first: the largest, then one with the user's stars, tags, album or edits, then one in an Apple Photos album, then the oldest. "Select extras" selects the others, except any with the user's stars, Pick, favorite, title, tags, album or edits; it changes nothing until they are archived. Burst shots and cropped or adjusted versions aren't duplicates. The number in the sidebar is how many extras there are.

**Similar shots.** The same scene taken again within a minute, each set on its own row in the order taken, newest set first. The user selects the ones to keep, in one row or several; "Archive the others" archives the rest of those rows and goes on to the next, with Undo. Rows without a selected photo are left alone. Exact copies are only under Duplicates. The number in the sidebar is how many photos are in sets.

**Screenshots.** What Apple Photos marks as a screenshot. Those that look accidental come first, starting a new row after them: lock screens, home screens and blank screens. The line above the grid says how many. "Select accidental" selects them, leaving out any with the user's stars, pick flag, title, tags, album, favorite or edits. Nothing is archived until the user does it. The number in the sidebar is all screenshots.

**Delete from Photos.** Only in Archived, for the selected photos. macOS asks each time, then Photos keeps them in Recently Deleted for about 30 days, on every device that shares the iCloud library. Safelight keeps its record of them in case they are recovered. AI apps can't do this.

**Titles and tags.** Kept only in Safelight. A title is shown instead of the filename, which stays on its own line; exports use the filename. Tags are typed with commas between them; for several photos, only the tags all of them have are listed, and only those can be removed.

**Info panel, one photo.** Preview, title or name, Taken, Place, Size (after crop), Albums, Edits ("None", "Custom", a preset name, or "Golden Hour + teal" when a look is added). Then Pick, Reject, Edit photo, Apply a preset, Add to album, Add to or Remove from favorites, Copy edits, Paste edits.

**Info panel, several.** "3 photos selected", "Edit first photo", and actions apply to all. Pick and Reject light up only when every photo has that flag; pressing a lit one clears it. Copy is off.

**Add to album.** Checkboxes for Safelight albums. When only some selected photos are in one, it shows "2 already in" and is left alone unless the user changes it. Confirm with "Albums updated".

**Empty**
- Filters hide everything: "No photos match", "Try a lower rating, a different flag or another search.", "Clear filters".
- Nothing here: "Nothing here yet", "Show all photos". In an album: "Select photos in your library, then choose Add to album." Elsewhere: "Photos show up here as you flag, favorite or edit them."

## Edit (`07`–`10`)

Photo in the middle, tools under it, filmstrip of the current Library list at the bottom, panel on the right.

**Tools.** Undo, Redo, Crop, Original (shows the photo without adjustments but with its crop), Compare (a before/after split with a Divider slider, labels "Before" and "After"), Zoom 2× (scroll to move around). Changing a slider turns Original off. In the app, let the divider also be dragged on the photo.

**Panel.** Histogram of the edited photo: 64 steps per channel, red, green and blue overlapping. Then folding sections; Light and Color start open.

| Section | Controls |
|---|---|
| Light | Exposure, Contrast, Highlights, Shadows, Whites, Blacks |
| Color | Temperature, Tint, Vibrance, Saturation |
| Look | Imported LUT menu, Amount, Import. Empty: "Import a .cube file to use it here." |
| Curve | Tone curve |
| Color mixer | Eight color buttons; Hue, Saturation, Brightness for the chosen one (starts on Blue) |
| Toning | Shadow color and amount, Highlight color and amount |
| Depth light | Near brightness, Far brightness, Near warmth, Far warmth, Reach, Softness. Added after the mockup |
| Fog | Fog, Fog start. Added after the mockup |
| Lamp | Brightness, warmth, spread, depth, across, down. While the section is open, a ring on the photo moves the lamp. Added after the mockup |
| Detail and effects | Clarity, Dehaze, Sharpening, Noise reduction, Vignette, Grain |
| History | Every step, newest first. Click to go back or forward |

Bottom of the panel: Copy edits, Paste edits, Save as preset, Reset.

**Sliders.** The number beside each can be typed. Values are held to the range. Double-clicking the label resets that slider. The filled part starts at zero, not at the left. One drag is one undo step, named like "Contrast +20" or "Blue saturation -35".

**Undo.** Each photo has its own history. A new change after undoing drops the steps ahead.

**Curve.** Click empty space to add a point, up to 8 in total. Drag to move; points can't pass each other (minimum gap 0.02). Double-click or Delete removes a point; the two end points can't be removed. Arrow keys move the focused point by 0.02.

**Crop.** The photo is shown whole, with the crop bright and the rest dimmed, thirds lines and four corner handles.
- Shape: Freeform, Original, Square, 3:2, 2:3, 4:5, 16:9. Straighten −20° to 20° in steps of 0.1. Rotate turns 90° clockwise. Flip mirrors left to right.
- Drag inside to move, drag a corner to resize. Smallest side is 8% of the photo. Arrow keys move the crop by 1%.
- Straightening zooms in just enough that no empty corners show.
- Done keeps it as one "Crop" step. Cancel restores everything from before. Leaving the screen or photo counts as Done.

**Copy and paste.** Everything except crop, straighten, rotate and flip. In Library, paste goes to all selected photos.

**Save as preset.** Stores changed settings, the curve and the look, not the crop. Goes in "My presets". Taken name: "That name is taken. Try another."

**Reset** removes everything including crop, with an Undo message "Edits removed".

**Can't load the photo:** "This photo couldn't be opened. Try selecting it again." While an iCloud original downloads, show the best available version and small progress; don't block the sliders.

## Presets (`11`)

Left: Import, a group menu, and a tile per preset drawn from the active photo at full strength. Center: large preview with the preset's name. Below: Strength 0–100%, Show original, Select all / Select one, "Apply to 3 photos". Filmstrip with check buttons.

- Choosing a tile only previews. Nothing changes until Apply.
- Apply shows "Applied Golden Hour to 3 photos" with Undo, which undoes all of them. Skip any photo changed since.
- Groups in order: newest additions first (My presets, Imported presets, Looks), then Color, Film, Black and white, Mood.
- How presets combine with existing edits is in `image-pipeline.md`.
- Deleting or renaming user presets isn't in the mockup. Add both to a right-click menu; built-in ones can't be changed. Photos that use a deleted look keep it.

## Import

From the Import button, or by dropping files anywhere in the window ("Drop .cube or .xmp files to import"). Several at once is fine. Rules and messages are in `import.md`.

- One bad file never stops the others.
- All fine: "Imported teal", with Show to open Presets. Any problem or anything left out: a list with the result for each file, titled "Imported 3 of 8 files" or "Nothing was imported".
- If exactly one LUT is imported from Edit, it's applied to the current photo straight away and can be undone.

## Export (`12`)

For all selected photos: Format (JPEG, PNG), Long edge (Original size, 1080 px, 640 px), Quality 50–100%, starting at 90, hidden for PNG. Never enlarge. Title "Export 3 photos"; the button shows "Exporting 2 of 3".

- Filename is the photo's name plus the new extension; add " 2" when it exists.
- Embed an sRGB profile. Keep the capture date. **Leave out location** unless the user asks for it.
- If one fails, finish the others and list the failures. Allow cancelling.

## AI access

Off until the user turns it on, in the dialog behind the sparkles button or the Safelight menu. AI apps start `Safelight.app/Contents/MacOS/safelight-mcp`, which passes requests to the open app through a socket file only this Mac user can open. There is no network port. If Safelight is closed, it is opened.

- **Can:** list and find photos; look at them, at most 1,024 pixels, without metadata; set titles, stars, flags, favorites, tags and the archive; fill Safelight albums; edit.
- **Can't:** delete, export, change Photos, read locations, or download originals from iCloud.
- A request with a mistake in it changes nothing.
- Edits are steps in the photo's history. Every change shows a message with Undo and is in the dialog's list, which also says which photos were looked at. Undo leaves alone what the user changed since.

## Shortcuts (`13`)

| Key | Action |
|---|---|
| G / E / D | Library, Edit, Presets |
| Arrows | Move between photos; with ⇧, extend the selection (not in Edit) |
| 0–5 | Rating |
| P / X / U | Pick, reject, clear flag |
| A | Archive, or move out of the archive |
| R | Crop (opens Edit if needed) |
| \ | Show the original |
| ⌘Z / ⇧⌘Z | Undo, redo. Outside Edit, ⌘Z undoes the last batch while its message is showing |
| ⌘C / ⌘V | Copy, paste edits |
| ⌘A | Select everything shown (not in Edit) |
| Esc | Cancel crop; otherwise reduce the selection to the active photo |
| Return | Finish crop |
| Double-click a label | Reset that slider |

Single-letter keys do nothing while typing in a field or while a dialog is open.

## Accessibility

Every control has a spoken label. Photos read like "IMG_2041, 4 stars, pick, edited". Everything can be reached by keyboard, with a visible focus ring. Respect Reduce Motion.
