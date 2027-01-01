# Importing LUTs and Lightroom presets

Reference code: `mockups/js/import.js`. Sample files and expected results: `fixtures/`. Files come from the internet, so treat them as untrusted: check sizes and counts before allocating, and don't load external entities in XML.

## For every file

- Accept `.cube`, `.xmp` and `.phosfilm`, any letter case, up to 80 MB.
- Names already in use get " 2", " 3" and so on, ignoring case.
- `.lrtemplate`: "This is Lightroom's older preset format. Open it in Lightroom and export it as .xmp first."
- Photos dropped on the window, or imported from a camera, are added to Apple Photos, one at a time. macOS decides what is a photo.
- Videos and folders are turned down, each with its own message.
- Anything else: "Only photos, and .cube, .xmp and .phosfilm files, can be imported."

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
| `ColorGrade…Lum` | color grading brightness |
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
