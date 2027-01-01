# Design reference

Dark and quiet so the photo is the brightest, most colorful thing on screen. All grays are neutral: a tint around a photo changes how its colors look. Measurements are in points. The pictures in `screens/` are 1360 × 840 at one pixel per point, so they can be measured directly. They contain stock photos and are for reference only.

## Colors

| Name | Value | Use |
|---|---|---|
| bg | `#141414` | Window, grid, text fields, curve |
| stage | `#191919` | Behind the large photo |
| panel | `#1f1f1f` | Bars, sidebar, side panels |
| raise | `#2d2d2d` | Buttons, row hover |
| raise-2 | `#3a3a3a` | Button hover, selected row, selected segment |
| line | `#323232` | Dividers between sections |
| well | `#101010` | Histogram, segmented control background |
| film | `#171717` | Filmstrip |
| dialog | `#242424`, border `#444444` | Dialogs |
| field border | `#5c5c5c` | Text fields and menus |
| text | `#eeeeee` | Text |
| muted | `#adadad` | Secondary text |
| disabled | `#858585` on `#2b2b2b` | Disabled buttons |
| accent | `#f6f3ee`, hover `#ffffff` | Selected photo, the one main button, focus ring, progress |
| warm, cool | `#ff8a3d`, `#5f8bff` | The left and the right edge of what has the accent, 1.5 to 2 wide, as in the icon |
| on accent | `#141414` | Text on accent |
| error | `#ff9c86` | Error text |

Use the accent for nothing else. Pressed toggles (Pick, Compare) are `raise-2` with a 1.5-point `#d0d0d0` outline and white semibold text, so that they don’t look like the main button.

- Histogram: `#b23a3a`, `#3a9a3a`, `#3a5cc4`, added together where they overlap.
- Mixer buttons: `#e25454 #e58a3c #dcc63f #55b95a #45bcc0 #4f7fe6 #8f62dc #d256b8`.
- Slider tracks: Temperature `#4f86d8 → #8a8a8a → #e0b040`. Tint `#54a854 → #8a8a8a → #c45ec0`. Hue `#e05050 #d8c840 #4cc060 #44b8c8 #5068e0 #c850c8 #e05050`.

## Type

System font (SF). Line height 1.5. Numbers use equal-width digits.

| Size | Weight | Use |
|---|---|---|
| 12 | 600 | Sidebar headings, muted; photo tags (400) |
| 13 | 400 | Everything by default; 600 for section headings and main buttons |
| 15 | 600 | App name (700), panel and dialog titles |
| 20 | 650 | Library title |
| 32–48 | 700 | Connect headline, 3.6% of window width; line height 1.08 |
| 16 | 400 | Connect body text |

## Spacing and shape

Steps: 4, 8, 12, 16, 24, 32, 48. Corners: 6 for controls, 3 for photos, 8 for the segmented control and messages, 12 for dialogs. Motion is 180 ms ease-out, for hover and folding only.

## Layout

| Part | Size |
|---|---|
| Top bar | 52 high |
| Library | sidebar 224, info panel 272, grid fills the rest |
| Edit | panel 312, tools 48 high, filmstrip thumbnails 64 high |
| Presets | list 348 wide, two tiles across with 12 between |
| Histogram | 92 high |
| Grid | 8 between photos, 12 between rows, 26 for the line under each photo |
| Events, Albums | covers at least 240 wide, 14 apart, 0.63 as high, 3 between their photos; 62 under each for two lines and space; 34 for a kind of album. A month's heading: 46 high, 20 semibold, 12 more above it and a line, except above the first; it stays at the top. The right edge, on a page of more than 6 windows: 52 wide, 44 of it taken from the covers, months at least 4 apart and years 17; its preview 236 wide. A month's everyday photos: a row of squares 64 high, 4 apart, 28 under it, 168 at the left for its name |
| Stage | 20 of space around the photo |
| Progress mark | 16 across, between name and count: a ring of 2 that fills, with a pause sign when paused; ten dots while a group waits |
| Section heading | 40 high |
| Dialog | 400 wide, 24 padding |

Below 1080 wide: the sidebar slides over the grid, and the info, edit and preset panels become 240, 280 and 264. Set the minimum window size to 900 × 600 and open at 1360 × 840.

### On iPhone and iPad

What is under the photo, or 360 wide beside it from 700 wide on. The user chose this layout, tabs and a dial, on 31 December 2026. Nothing to tap is smaller than 44 each way.

| Part | Size |
|---|---|
| Photos, Events, Albums | 56 high; the filters, when shown, 96 |
| Looking at a photo | stars and flags 56, the filmstrip, then 64 for Favorite, Share and Edit photo. In one row from 700 wide on, and no filmstrip on screens less than 560 high |
| Editing | the name and number 44, the dial 60, the settings 58, the sections 44, the tools 56 |
| Dial | 480 from one end to the other with 40 marks, 52 at either side for − and +. To the left is more. While it turns, all but the photo and the dial is at 20% |
| Beside the photo | sliders in place of the dial, as there is room for all of a section |

## Parts

- **Button:** 32 high, 12 side padding, `raise`. One accent button per area at most. Large (44 high) on Connect only.
- **Eclipse:** on Connect, behind the tiles, which are `#242424` where it is dark. The icon’s ring, 82% of the shorter side across. Its light goes around clockwise in 24 seconds, 30 pictures a second; it stands still with Reduce Motion.
- **Slider:** label left, value right in a 52-wide field, track below. Track 3 high in `#5e5e5e`, filled `#e4e4e4` from zero to the value. Handle 14 across, `#f2f2f2`.
- **Selected photo:** 3-point accent outline outside the photo. Among several, only the active one has the warm and cool edges.
- **Check button:** 24 circle, 6 from the top left. Shown on hover, and on every selected photo when several are selected. Always shown in the Presets filmstrip.
- **Focus:** 2-point accent ring, 2 outside. White on photos.
- **Crop:** 1.5-point white border, thirds at 40% white, outside dimmed with `#161616` at 72%, corner marks 4 thick with a 28 × 28 grab area.
- **Message (toast):** `#f0f0f0` with dark text, bottom center. 4 seconds, or 7 with an action.
- **Icons:** 16-point outlines, 1.6 stroke, round ends. The app uses SF Symbols.

## Pictures

`00-connect` · `01-permission` (an old mockup; macOS draws this one) · `02-denied` · `03-importing` · `04-library` · `05-library-multi` · `06-library-empty` · `07-edit` · `08-edit-curve-compare` · `09-edit-look-toning` · `10-edit-crop` · `11-presets` · `12-export` · `13-shortcuts`
