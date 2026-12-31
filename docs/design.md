# Design reference

Dark and quiet so the photo is the brightest, most colorful thing on screen. All grays are neutral: a tint around a photo changes how its colors look. Measurements are in points. The pictures in `screens/` are 1360 × 840 at one pixel per point, so they can be measured directly. They contain stock photos and are for reference only.

## Colors

| Name | Value | Use |
|---|---|---|
| bg | `#1a1a1a` | Window, grid, text fields, curve |
| stage | `#202020` | Behind the large photo |
| panel | `#262626` | Bars, sidebar, side panels |
| raise | `#333333` | Buttons, row hover |
| raise-2 | `#3f3f3f` | Button hover, selected row, selected segment |
| line | `#393939` | Dividers between sections |
| well | `#161616` | Histogram, segmented control background |
| film | `#1d1d1d` | Filmstrip |
| dialog | `#2b2b2b`, border `#4a4a4a` | Dialogs |
| field border | `#5c5c5c` | Text fields and menus |
| text | `#eeeeee` | Text |
| muted | `#b0b0b0` | Secondary text |
| disabled | `#858585` on `#2b2b2b` | Disabled buttons |
| accent | `#ff6f4f`, hover `#ff8569` | Selected photo, the one main button, focus ring, progress |
| on accent | `#1c0a05` | Text on accent |
| error | `#ff9c86` | Error text |

Use the accent for nothing else. Pressed toggles (Pick, Compare) are `#eeeeee` with `#161616` text.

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
| Stage | 20 of space around the photo |
| Section heading | 40 high |
| Dialog | 400 wide, 24 padding |

Below 1080 wide: the sidebar slides over the grid, and the info, edit and preset panels become 240, 280 and 264. Set the minimum window size to 900 × 600 and open at 1360 × 840.

## Parts

- **Button:** 32 high, 12 side padding, `raise`. One accent button per area at most. Large (44 high) on Connect only, where the main one is `#f6f3ee` with `#1a1a1a` text and a 2-point edge, `#ff8a3d` on the left to `#5f8bff` on the right.
- **Eclipse:** on Connect, behind the tiles, which are `#242424` where it is dark. The icon’s ring, 82% of the shorter side across. Its light goes around clockwise in 24 seconds, 30 pictures a second; it stands still with Reduce Motion.
- **Slider:** label left, value right in a 52-wide field, track below. Track 3 high in `#5e5e5e`, filled `#e4e4e4` from zero to the value. Handle 14 across, `#f2f2f2`.
- **Selected photo:** 3-point accent outline outside the photo. The active one among several gets another 2-point white ring.
- **Check button:** 24 circle, 6 from the top left. Shown on hover, and on every selected photo when several are selected. Always shown in the Presets filmstrip.
- **Focus:** 2-point accent ring, 2 outside. White on photos.
- **Crop:** 1.5-point white border, thirds at 40% white, outside dimmed with `#161616` at 72%, corner marks 4 thick with a 28 × 28 grab area.
- **Message (toast):** `#f0f0f0` with dark text, bottom center. 4 seconds, or 7 with an action.
- **Icons:** 16-point outlines, 1.6 stroke, round ends. The app uses SF Symbols.

## Pictures

`00-connect` · `01-permission` (macOS draws this one) · `02-denied` · `03-importing` · `04-library` · `05-library-multi` · `06-library-empty` · `07-edit` · `08-edit-curve-compare` · `09-edit-look-toning` · `10-edit-crop` · `11-presets` · `12-export` · `13-shortcuts`
