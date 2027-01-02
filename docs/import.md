# Importing LUTs and Lightroom presets

Reference code: `mockups/js/import.js`. Sample files and expected results: `fixtures/`. Files come from the internet, so treat them as untrusted: check sizes and counts before allocating, and don't load external entities in XML.

## For every file

- Accept `.cube`, `.xmp`, `.phosfilm` and `.phospreset`, any letter case, up to 80 MB.
- Names already in use get " 2", " 3" and so on, ignoring case.
- `.lrtemplate`: "This is Lightroom's older preset format. Open it in Lightroom and export it as .xmp first."
- Photos dropped on the window, or imported from a camera, are added to Apple Photos, one at a time. macOS decides what is a photo.
- Videos and folders are turned down, each with its own message.
- Anything else: "Only photos, and .cube, .xmp, .phosfilm and .phospreset files, can be imported."

## `.cube`

Becomes a **look**, in the group "Looks", named after the file. Save the table in Phos's own storage.

- Ignore blank lines, lines starting with `#`, `TITLE`, and unknown keywords. Accept any line ending.
- `LUT_3D_SIZE` 2–129. Rows are red, green, blue, with red changing fastest.
- `LUT_1D_SIZE` 2 or more: one curve per channel, interpolated linearly.
- `DOMAIN_MIN` and `DOMAIN_MAX` give the input range, default 0 to 1. `LUT_3D_INPUT_RANGE` and `LUT_1D_INPUT_RANGE` give one range for all channels.
- Output values outside 0–1 are allowed and clipped at the end of the pipeline.

| Problem | Message |
|---|---|
| A row with fewer than three numbers, or not a number | "It contains a damaged color row." |
| Both 1D and 3D sizes | "It combines two tables in one file, which isn't supported yet." |
| No size | "It doesn't look like a .cube LUT." |
| Size out of range or not whole | "Its table size isn't supported." |
| Wrong number of rows | "It is incomplete: some color rows are missing." |
| A minimum not below its maximum | "Its color range isn't valid." |

A `.cube` file doesn't say which color space it expects. Phos assumes ordinary sRGB pictures. LUTs made for video log footage will look wrong, and that's expected.

## `.phosfilm`

Becomes a **look** too, in the group "Film stocks", named after its `TITLE`. The format is in `film.md`.

| Problem | Message |
|---|---|
| No `PHOS_FILM` | "It doesn't look like a film for Phos." |
| A version other than 1 | "It was made for a newer version of Phos." |
| Anything missing, too many, or out of range | "The film file is damaged or incomplete." |

## `.phospreset`

A preset of the user's, saved with Export in a preset's menu or in the Presets menu (`src/preset_files.blood`). JSON in UTF-8:

```json
{"phos_preset": 1, "name": "Blue evening", "only_look": false, "edit": {}, "lut": {"dims": 3, "n": 33, "range": [0,0,0,1,1,1], "rgb": "base64"}}
```

- `edit` is an edit as the database keeps it (`image-pipeline.md`), so new settings need nothing here. Crop, turns, repairs and the name of a preset in it are written empty and ignored when read.
- `only_look`, when true: a look from a `.cube` file, without settings. It goes to "Looks" again. Everything else goes to "Imported presets".
- `look.id` says where the look is, as its number in the database means nothing elsewhere:
  - `film-…`: a film in the app, by its id. Its numbers are never written: they are CC BY-SA.
  - `lut`: in `lut`, with `dims`, `n`, `range` and `rgb` of `Table`; `rgb` is 32-bit floats, little-endian, in base64. The same limits as for `.cube`. Phos says that the user should check whether they may share it.
  - `film`: an imported film. Phos doesn't keep the credit its license may ask for, so it is only named. When read, an imported film of that name is used if there is one.
- Values are held to their ranges. At most 1,000 settings and 256 curve points.
- A change that older versions would read wrongly raises `phos_preset`. New settings don't: older versions leave them out and say so.

| Left out | Named as |
|---|---|
| Settings or parts of the edit this version doesn't know | glow, layers and 2 more, which this version of Phos doesn't know |
| A look with no table, or a film in the app that this version doesn't have | the look "Teal", which isn't in the file |
| An imported film that isn't here | the film "Matinee", which has to be imported separately |

| Problem | Message |
|---|---|
| No `phos_preset` | "It doesn't look like a preset from Phos." |
| Another version, or an edit with a higher `v` | "It was made with a newer version of Phos." |
| Not valid JSON, something missing, a curve that runs backward or leaves the square | "The preset file is damaged or incomplete." |
| A wrong size, range or number in `lut` | "Its look is damaged." |
| Everything is at its default | "It doesn't change anything." |
| The same, and something was left out | "There is nothing in it that Phos can use. Left out: …" |
| The same, and it needs an imported film | "It only has a film that isn't in the file: "Matinee"." |

## Lightroom `.xmp`

Becomes a preset in "Imported presets". Name: `crs:Name` (first `rdf:li`), or the filename.

**Where to look.** Settings are in the namespace `http://ns.adobe.com/camera-raw-settings/1.0/`, as attributes or child elements of `rdf:Description`. Match the namespace, not the `crs` prefix. **Use only descriptions directly inside `rdf:RDF`.** Nested ones belong to embedded profiles and masks, and reading them gives wrong results.

| Lightroom | Phos | Change |
|---|---|---|
| `Exposure2012` | `exposure` | limited to ±4 |
| `Contrast2012` `Highlights2012` `Shadows2012` `Whites2012` `Blacks2012` | same names, lowercase | |
| `IncrementalTemperature`, `IncrementalTint` | `temp`, `tint` | |
| `Vibrance`, `Saturation`, `Clarity2012`, `Dehaze` | same | |
| `Sharpness` (0–150) | `sharpen` | divide by 1.5 |
| `LuminanceSmoothing` | `noise` | |
| `PostCropVignetteAmount` | `vignette` | |
| `GrainAmount` | `grain` | |
| `SplitToningShadowHue`, `…ShadowSaturation` | `shHue`, `shAmt` | |
| `SplitToningHighlightHue`, `…HighlightSaturation` | `hiHue`, `hiAmt` | |
| `ColorGradeMidtoneHue`, `…MidtoneSat` | `midHue`, `midAmt` | |
| `ColorGradeGlobalHue`, `…GlobalSat` | `allHue`, `allAmt` | |
| `ColorGradeShadowLum`, `…MidtoneLum`, `…HighlightLum`, `…GlobalLum` | `shLum`, `midLum`, `hiLum`, `allLum` | the same parts and direction; how strong is ours |
| `HueAdjustmentRed` … `Magenta` | `m0h` … `m7h` | |
| `SaturationAdjustmentRed` … | `m0s` … | |
| `LuminanceAdjustmentRed` … | `m0l` … | |
| `ToneCurvePV2012` | curve | points ÷ 255 |
| `ToneCurvePV2012Red`, `Green`, `Blue` | the curves of red, green and blue | the same |

- Round to two decimals and hold to the slider's range.
- **Black and white** (`ConvertToGrayscale` is True, or `Treatment` contains "black"): `saturation` −100, and `GrayMixerRed` … become `m0l` ….
- **Hues** count only when the saturation that goes with them isn't 0: Lightroom also writes those it doesn't use.
- **Curve:** sort by input and drop points within 0.004 of the previous one. If no point is more than 0.004 off the straight line, there's no curve. Lightroom allows more than 8 points; keep them all.

**Left out, and say so.** The result reads "Left out: texture, the Adobe profile."

| Found | Named as |
|---|---|
| `Temperature` | fixed white balance |
| `Texture` not 0 | texture |
| `ParametricShadows`, `Darks`, `Lights`, `Highlights` | curve region sliders |
| elements ending in `Corrections` with content | masks |
| `Look` or `RGBTable` | the Adobe profile |
| `LensProfileEnable` is 1 | lens correction |

| Problem | Message |
|---|---|
| Not valid XML | "The file is damaged or isn't a Lightroom preset." |
| No Lightroom settings | "It has no Lightroom settings in it." |
| A profile (`PresetType` "Look", or `RGBTable`) with nothing usable | "It is an Adobe profile, not a preset. Only presets can be imported." |
| No setting we know | "It has no settings Phos can use. It may be from an older Lightroom version." |
| Everything is at its default, something was left out | "It only changes things Phos doesn't support yet: texture." |
| Everything is at its default | "It doesn't change anything." |

Imported presets give a similar mood, not an exact match: Lightroom's own formulas are private. Don't promise more in the interface.
