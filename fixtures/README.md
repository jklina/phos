# Test files

All made for this project; no real photos, commercial LUTs or presets.

| File | Contents |
|---|---|
| `presets.json` | The 16 built-in presets, ready to load. Setting names are in `docs/image-pipeline.md` |
| `color-expected.json` | 76 edits applied to 15 flat colors, with the mockup's exact output |
| `detail-expected.json` | The mockup's output for a textured picture: the detail steps and geometry |
| `import-expected.json` | What importing each file below should give |
| `raw/` | `steps.dng`, a RAW file with known steps of light up to two stops above white, and `make.py`, which makes it. macOS doesn't open one much smaller |
| `hdr/` | `pq.png`, a gray picture in PQ with a patch four times as bright as white, and `make.py`, which makes it |
| `camera/` | `shot.png`, whose Exif data has a camera, place, copyright and date, and `make.py`, which makes it |
| `luts/` | Good `.cube` files, and `bad-*` ones that must be refused |
| `lightroom/` | Good `.xmp` files, and `bad-*` ones that must be refused |
| `blue-evening.phospreset` | A preset file with a small LUT and a setting Phos doesn't have, `glow`. It has to keep opening |

**Using `color-expected.json`.** For each case, start from `defaults`, apply `settings`, then `curve` and `look` if present. Render each input as a flat 64 × 64 image and compare the pixel at 32,32 (`center`) or 1,1 (`corner`). Allow ±2 per channel.

**What it doesn't cover.** Flat color has no detail, so sharpening, noise reduction and clarity do nothing here, and highlights and shadows don't show their local behaviour. Grain is random and left out. `detail-expected.json` covers all of those but grain, which has to be compared by eye.

**Useful checks for looks.** `identity-17` and `domain-0-2` leave a photo unchanged. `channel-rotate-33` turns `[131, 96, 59]` into `[96, 59, 131]`; swapped axes show up at once. `invert-1d` gives a negative.
