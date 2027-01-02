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
- Clipping: shadows `#407aff`, highlights `#ff4030`, on the photo and in the histogram's corners: triangles in 22 × 22, outlined in `#707070` while nothing is clipped.
- Mixer buttons: `#e25454 #e58a3c #dcc63f #55b95a #45bcc0 #4f7fe6 #8f62dc #d256b8`.
- Curves: white, red `#e05050`, green `#4cc060`, blue `#6f8cff`, 2 wide; those not chosen 1.5 at 45%. Grid `#2c2c2c`, straight line `#5a5a5a`.
- Grading wheel, clockwise from the top: `#d65a5a #cfc04c #58b868 #50b0be #5b70d8 #c05cc0`.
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
| Edit | panel 312, tools 48 high, and 40 more for the sliders under them while cropping; filmstrip thumbnails 64 high |
| Presets | list 348 wide, two tiles across with 12 between |
| Histogram | 92 high |
| Grid | 8 between photos, 12 between rows, 26 for the line under each photo |
| Events, Albums | covers at least 240 wide, 14 apart, 0.63 as high, 3 between their photos; 62 under each for two lines and space; 34 for a kind of album. A month's heading: 46 high, 20 semibold, 12 more above it and a line, except above the first; it stays at the top. The right edge, on a page of more than 6 windows: 52 wide, 44 of it taken from the covers, months at least 4 apart and years 17; its preview 236 wide. A month's everyday photos: a row of squares 64 high, 4 apart, 28 under it, 168 at the left for its name |
| Stage | 20 of space around the photo |
| Progress mark | 16 across, between name and count: a ring of 2 that fills, with a pause sign when paused; ten dots while a group waits |
| Section heading | 40 high |
| Dialog | 400 wide, 24 padding |
| Export dialog | Up to 1180 × 760, the settings at the right 336 wide. They come in parts that fold, one open at a time, each with a line that says what is set. Frame and Watermark have a tick, which keeps the settings when it is off |
| Color to choose | Round, 22, with a ring of 2 around the chosen one |
| Strip of an export | 84 high, below the preview, with each photo in its frame |

Below 1080 wide: the sidebar slides over the grid, and the info, edit and preset panels become 240, 280 and 264. Set the minimum window size to 900 × 600 and open at 1360 × 840.

## Parts

- **Button:** 32 high, 12 side padding, `raise`. One accent button per area at most. Large (44 high) on Connect only.
- **Eclipse:** on Connect, behind the tiles, which are `#242424` where it is dark. The icon’s ring, 82% of the shorter side across. Its light goes around clockwise in 24 seconds, 30 pictures a second; it stands still with Reduce Motion.
- **Slider:** label left, value right in a 52-wide field, track below. Track 3 high in `#5e5e5e`, filled `#e4e4e4` from zero to the value. Handle 14 across, `#f2f2f2`.
- **Sections of the Edit panel:** opening one closes the others, and it scrolls into view. Closed, Curve, Color mixer and Grading show what they changed at the right of their heading: the curves in 24 × 16, a dot of 8 for each color, four dots for the wheels.
- **What to change:** the top of the Edit panel, 48 high, with Add mask at the right. Once there are masks, tiles of 61 × 38 below it, four in a row, the whole photo first, each with a name at 12. The chosen one has the outline of a selected photo. A chosen mask takes the place of the sections: its name, five buttons of 28, then Where, Light and Color, which stay open together.
- **Range:** a track with a handle at each end, under 20 of what there is to choose from: dark to light, or how much of the photo is at each distance.
- **Mask on the photo:** white lines of 1.5 on a dark edge. Solid is what it is, dashes are where its edge starts or ends. A brush is a ring, as in Repair. Handles 9 across, the middle 12.
- **Choices in a section:** a segmented control of 32 (28 beside other things) across the panel. A line of 2 under a name says it has changes.
- **Graph:** as wide as the panel, 232 high for curves and 150 for the mixer, points 11 across in a dark ring, the chosen one in a light one. What the chosen point is at is written in the top left, 12 `#c4c4c4`.
- **Color wheel:** 168 across with a ring of 7, handle 14, the other wheels' colors as dots of 7. Direction is the color, distance the amount; both as numbers at the right. Each section fits the smallest window without scrolling.
- **Selected photo:** 3-point accent outline outside the photo. Among several, only the active one has the warm and cool edges.
- **Check button:** 24 circle, 6 from the top left. Shown on hover, and on every selected photo when several are selected. Always shown in the Presets filmstrip.
- **RAW badge:** 32 × 16, 6 from the top right, `RAW` at 10 semibold on 85% of the background color. Not on photos too narrow for stars.
- **Focus:** 2-point accent ring, 2 outside. White on photos.
- **Crop:** 1.5-point white border, thirds at 40% white, outside dimmed with `#161616` at 72%, corner marks 4 thick with a 28 × 28 grab area.
- **Message (toast):** `#f0f0f0` with dark text, bottom center. 4 seconds, or 7 with an action.
- **Icons:** 16-point outlines, 1.6 stroke, round ends. The app uses SF Symbols.

## Pictures

`00-connect` · `01-permission` (an old mockup; macOS draws this one) · `02-denied` · `03-importing` · `04-library` · `05-library-multi` · `06-library-empty` · `07-edit` · `08-edit-curve-compare` · `09-edit-look` · `10-edit-crop` · `11-presets` · `12-export` · `13-shortcuts` · `14-edit-mixer` · `15-edit-grading`
