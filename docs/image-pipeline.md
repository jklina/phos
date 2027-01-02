# Image pipeline

The app's version is the shader in `native/render.m`, made from the one in `mockups/js/engine.js`. If this page and the mockup's shader differ, the shader is right. `fixtures/color-expected.json` has the results it must give; `blood test` checks them.

## The edit

An edit is a small record. The photo itself is never changed.

```json
{
  "p": { "exposure": 0.15, "temp": 32 },
  "curve": [[0, 0], [1, 1]],
  "crop": { "x": 0, "y": 0, "w": 1, "h": 1 },
  "angle": 0, "rot": 0, "flip": false, "vertical": 0, "horizontal": 0,
  "preset": "Golden Hour", "strength": 100,
  "look": { "id": "…", "name": "teal", "amount": 100 },
  "repairs": [{ "patch": 7, "x": 0.2, "y": 0.4, "w": 0.1, "h": 0.1 }],
  "masks": [{ "id": 1, "kind": "linear", "name": "Sky", "y": 0.3, "set": { "exposure": -0.8 } }]
}
```

`red`, `green` and `blue` are curves like `curve`, for one color each, and are left out while straight. `crop` is a fraction of the straightened photo. `rot` counts quarter turns, 0–3. `vertical` and `horizontal` are perspective, −100 to 100, and left out when both are 0. `look` can be null, and `repairs` is left out when there are none; `patch` is a number in the database's `patch` table, the rest is where it lies on the photo before turning and cropping. `masks` is left out when there are none; see "Masks" below. Store a version number with each saved edit so formulas can change later without altering old photos.

A RAW file comes in with values up to about 1.2, where other photos end at 1. Step 11 bends .8 to 1.2 into .8 to 1 for those, so what is brighter than white is still there for the steps before it.

`hdr`, 0 to 100 and 100 unless changed, doesn't change the picture. It is how much of the light above white is added to it: the steps, in stops, come from the file's gain map, or for a RAW file from what step 11 took away. The light is the finished color times `2^(stops · hdr)`, so darkening a part darkens its light too.

| Setting | Range | Default |
|---|---|---|
| `exposure` | −4 to 4, step 0.05 | 0 |
| `contrast` `highlights` `shadows` `whites` `blacks` | −100 to 100 | 0 |
| `temp` `tint` `vibrance` `saturation` | −100 to 100 | 0 |
| `clarity` `dehaze` `vignette` | −100 to 100 | 0 |
| `sharpen` `noise` `grain` `fade` | 0 to 100 | 0 |
| `bloom` `halation` | 0 to 100 | 0 |
| `shAmt` `hiAmt` `midAmt` `allAmt` | 0 to 100 | 0 |
| `shHue`, `hiHue`, `midHue`, `allHue` | 0 to 360 | 220, 45, 30, 45 |
| `shLum` `midLum` `hiLum` `allLum` | −100 to 100 | 0 |
| `m0h` `m0s` `m0l` … `m7l` | −100 to 100 | 0 |

Mixer colors 0–7: Red, Orange, Yellow, Green, Aqua, Blue, Purple, Magenta.

## Order

Below, settings are divided by 100, except `exposure` and the hues. `c` is the color, 0–1, **sRGB-encoded** unless stated. `mix(a,b,t) = a + (b−a)·t`. `ss(a,b,x)` is smoothstep. `lum = .2126 R + .7152 G + .0722 B`. Work in 16-bit float.

1. **Geometry.** Find the source position for each output pixel: crop → undo perspective → undo straighten → flip → quarter turns. Straightening by `a` zooms by `|cos a| + |sin a| · max(w/h, h/w)`.
   - **Perspective** (not in the mockup) shows the photo as the same camera would have taken it turned up or down (`vertical`) and to the side (`horizontal`), by up to 30° each, as one turn around an axis between the two. The lens is taken to be as far away as the photo is long, about 36 mm. The picture is then the largest of the photo's shape, around the middle of where the photo's four corners land, that shows no empty corner. So a place in the photo is a fraction: `(m · v) / (1 + p · v)`; `Geometry` in `src/edit.blood` turns it both ways. The shader has a version of its own for it (`LEANS`): without perspective the pixels are the same as before it existed, to the last bit.
   - With perspective one step in the picture is more of the photo in some places than in others. Blur levels and grain follow that spot by spot. A film's grain and glow are as in the middle of the photo, everywhere. Zoom percent is that of the middle of the picture. The repair brush keeps its size on screen, so it covers more of the photo in some places; a line has the size for each spot.
2. **Noise reduction.** 5 × 5 neighbors, 1.3 px apart, weight `exp(−60·|n−c|²)`. `c = mix(c, average, noise)`
3. **Sharpening.** `c += (source − average of 4 direct neighbors) · sharpen · 2`
4. **Wide blur**, used by steps 5 and 9: a 3 × 3 (1‑2‑1) blur read from the mipmap level `max(0, log2(long edge) − 5.5)`, so it scales with the photo.
5. **Clarity.** `l = lum(c)`; `c += (l − lum(wide)) · clarity · 0.8 · (1 − 0.7·|2l−1|)`, then clip below 0.
6. **Dehaze.** `k = 0.22·dehaze`; `c = max(0, (c−k)/(1−k))`; `c = mix(lum(c), c, 1 + 0.25·dehaze)`
7. **Exposure and white balance**, in linear light, using plain gamma 2.2: `L = c^2.2 · 2^exposure`, then
   R × `(1 + .38·temp)(1 + .1·tint)`, G × `(1 + .03·temp − .2·tint)`, B × `(1 − .42·temp)(1 + .1·tint)`. Back with `^(1/2.2)`.
   - **Fog** goes in just before this step; **depth light**, then the **lamp**, right after it. None are in the mockup. See "Depth: light, fog and lamp" below.
8. **Local brightness.** `wl = (lum(wide^2.2) · 2^exposure)^(1/2.2)`
9. **Shadows, highlights.** `c *= 2^(1.15·shadows·(1 − ss(0, .62, wl)))`, then `c *= 2^(.85·highlights·ss(.35, 1, wl))`
10. **Whites, blacks.** `c += .28·whites·c²`, then `c += .18·blacks·(1 − clip(c))³`
11. **Soft highlight edge**, only when exposure is above 0 and only where `c ≥ .8`: `c = mix(c, 1 − .2·e^(−5(c−.8)), min(exposure, 1))`. Clip to 0–1.
12. **Contrast.** Positive: `mix(c, c²(3−2c), contrast)`. Negative: `mix(c, .5 + .55(c−.5), −contrast)`
13. **Curves.** First `curve`, the same for R, G and B, then `red`, `green` and `blue`, each for its color only. Each is a monotone cubic through the points, flat beyond the ends. Slopes are harmonic means of neighboring segments, 0 where the direction changes. See `curve_table` in `src/edit.blood`; `Edit.curves` puts the two together, so the shader gets one table of 1024 steps for each color.
    - **Fade** comes right after it. It is not in the mockup: `c += fade · (.16(1−c)² − .05c²)`, which lifts black to .16 and lowers white to .95.
14. **Color mixer**, in HSV. Centers at 0, 30, 60, 120, 180, 220, 270 and 315°. Each color's weight falls evenly to 0 at the next center, going around the circle. Add up weighted h, s, l; `gate = ss(.04, .25, S)`. Hue + `h·gate/12` of a turn; S × `(1 + s·gate)`, clipped; after converting back, `c *= 1 + .55·l·gate·S` with the original S. In Edit, the graph shows the same eight values, with straight lines between them because the weights fall evenly.
15. **Vibrance, saturation.** With `g = lum(c)` and `s` the HSV saturation, both taken once here: `c = mix(g, c, 1 + .9·vibrance·(1−s))`, then `c = mix(g, c, 1 + saturation)`
16. **Grading**, using the same `g`. First, not in the mockup, brightness: for shadows, midtones, highlights and everything, one after the other, `q = clip(c)`, `c += k·lum·w·q·(1 − q)`, with `k` .8, .6, .8 and .5, and for `w` the same parts as for the colors below, 1 for everything. `q·(1 − q)` is 0 at black and white, so those stay. With these `k`, whatever the four are, the slope from one gray to the next stays above 0.1: no gray overtakes a brighter one, and gradients stay smooth. At 100 each changes the grays in its middle by 25 to 38 of 255. With all four at 0 the step isn't in the shader at all (`LIFTS`), so older edits give the same pixels.

    Then the colors. Shadows: `c += (color(shHue) − .5) · .32·shAmt · (1 − ss(0, .65, g))`. Highlights: `c += (color(hiHue) − .5) · .26·hiAmt · ss(.35, 1, g)`. Then, not in the mockup, midtones: `c += (color(midHue) − .5) · .28·midAmt · ss(0, .5, g)·(1 − ss(.5, 1, g))`, and everything: `c += (color(allHue) − .5) · .24·allAmt`. `color` is the fully saturated hue.
    - **Bloom and halation** come between this step and the next. See "Glow" below.
17. **Look.** A film is in `film.md`. A LUT: Clip, scale from the LUT's input range to 0–1, look up with trilinear interpolation, sample cell centers `(q·(n−1) + .5)/n`, then `mix(c, result, amount)`.
18. **Vignette**, relative to the cropped picture: `d = 1.4142·distance from center` (corners are 1), `v = ss(.3, 1.05, d)`. Negative: `c *= 1 + .85·vignette·v`. Positive: `mix(c, white, .7·vignette·v)`.
19. **Grain.** `c += (noise − .5) · .24·grain · (1 − .6·|2g−1|)`. Clip.

## Measuring colors

`src/picking.blood`. A click on the photo looks at a square of 4 points of the screen: the picture is drawn there with only the steps up to the one in question, and the pixels are averaged in linear light.

- **Mixer.** Drawn with everything from step 14 on switched off, so the color is the one the mixer gets, not the one on screen. The color whose center is nearer has the larger weight; halfway they are equal. Below a saturation of .082, where the mixer's gate is open by a tenth, or a value of .05, the spot counts as gray and nothing is chosen.
- **Gray spot.** Drawn with only noise reduction, sharpening, clarity, dehaze, fog and low clouds, 1.5 stops darker so that RAW values above 1 aren't bent, then once more at a brightness that uses the 8 bits. With that `R, G, B`: `t = (B − R) / (.38R + .42B)`, `K = R(1 + .38t)`, `u = (G(1 + .03t) − K) / (.1K + .2G)`, which makes all three equal in step 7. Both are clipped to −1 to 1 and rounded to whole numbers; where `t` was clipped, `K` is the middle of red and blue. Depth light, toning and looks can still color it afterward. Burnt-out and nearly black spots are turned down.

**Clipped** means 255 in at least one color, or 0 in all three, in the finished picture. The histogram's corners fill from 0.05% of the picture on. The marks are drawn by `develop` only when `sl_render_surface` asks for them, which draws for the window; thumbnails, exports and pictures for AI apps come from other functions that can't.

## Masks

Up to 8 parts of the photo with exposure, contrast, highlights, shadows, temperature and saturation of their own. Not in the mockup. `src/masks.blood`, and the blocks `#if MASKS` in `native/render.m`.

**Where they come in.** At each pixel a mask's values, times how much it acts there, are added to the sliders of the whole photo, and the sums go into the steps those sliders have: 7 and 8 (exposure, temperature), 9 (shadows, highlights), 12 (contrast), 15 (saturation). So a mask's slider does what the one for the whole photo does, masks add up where they lie over each other whatever their order, a darker sky gets back what a RAW file has above white, and curves, mixer, grading, film, glow, vignette and grain fall on the result as on one picture. Done after the finished picture instead, highlights would be lost and a film would be edited over. The sums are held to ±8 for exposure, ±1 for contrast, ±2 for highlights, shadows and temperature, and −1 to 2 for saturation. Step 11 goes by the sum for exposure too.

**How much it acts,** 0–1, comes from the photo before step 2, with repairs, and never from what the sliders make of it, so a mask stays as it is while they move. Places are on the photo before turning and cropping, lengths in parts of its long edge. With `f` for feather:

- `linear`: `1 − ss(−f, f, q)`, where `q` is how far the place is below the middle line, after turning by `angle`.
- `radial`: `1 − ss(1 − f, 1, |(p/w, q/h)|)`.
- `brightness`: `band(lum, low, high, .02 + .3f)`. `band(v, lo, hi, s) = ss(lo − s, lo + .3s, v) · (1 − ss(hi − .3s, hi + s, v))`; an end at 0 or 1 is left out.
- `color`: `o = |C/(lum(C) + .08) − K/(lum(K) + .08)|` for the photo's color `C` and the chosen one `K`, which leaves brightness mostly out of it; then `1 − ss(.45·reach, .45·reach + .04 + .3f, o)`.
- `brush`: what was painted. `line` has four numbers for each spot: x, y, the radius, and 0 where a stroke starts or 1 where it goes on, plus 2 to erase. Between two spots of a stroke place and radius change evenly. With `d` the distance to the nearest point there and `r` its radius, a stroke is `s = 1 − ss(r(1 − f), r, d)`, and one pixel soft at least. In order, painting takes the larger of `s` and what is there, erasing the smaller of `1 − s` and what is there, so going over a place twice changes nothing. It is painted once per photo on 1,280 pixels (`sl_image_brush`), whatever is drawn with it.
- `depth`: `band(away, near, far, .01 + .35f)`, with `away` 0 for the nearest and 1 for the farthest. The other kinds can have `near` and `far` too, with a softness of .2, and are multiplied by that.
- `inverted`: `1 −` all of that.

Color and brightness are read from a copy no larger than about 1,300 pixels, so grain and noise don't show in the mask and a thumbnail has the same one as an export. A mask that takes a depth map does nothing until the map is there, also inverted.

**Without masks nothing changes.** The shader is compiled once more for photos with masks, when the first is drawn. The one for the others has none of this in it: even code that never runs changed the last bit of some pixels.

What Edit shows while you look at a mask is gray outside it: `mix(.38·lum(c) + .05, c, how much it acts)`. Only the window gets that.

## Repairs

They come before everything else, so all adjustments, thumbnails, exports and the depth map see the repaired photo. Not in the mockup. A patch is made once, when the user lets go of the brush, by a large model (Generate, `native/fill.m`) or a small one (Quick, `native/repair.m`); `native/render.m` (`sl_image_mend`) lays saved patches over the photo.

**Quick:**
1. The model, LaMa, sees a square around the brushed area: 3.3 times its longer side, at least 800 photo pixels, squeezed to 800 × 800. At 2.2 times it had too little to go by; giving it more pixels than 800 made fog and smudges. A line that comes back to its start counts as all inside it.
2. Along the edge, the difference between photo and fill is averaged per 4 × 4 pixels and spread over the inside (a Laplace equation), so no line shows in skies. Differences above 0.1 are taken for real edges and left alone.
3. Detail: the fill is blown up from 800 pixels, so it is softer than the photo. What is missing is copied from the photo within half a hole around it. Photo and fill are blurred alike (sigma 1.2 times the blow-up, at least 1.5), and the fill is cut into overlapping pieces of 48 pixels or more. Each piece gets the fine part (photo minus blurred photo) of the spot that differs least from it once blurred, out of 4,000 random ones.
   - Spots with a line or an edge in them are out: no sixteenth may hold more than 3.5 times the average detail.
   - A spot costs more when it is far away, was used before, or has lines that run another way than the fill's.
   - Of the 32 best, only those no stronger than usual among them count. Otherwise twigs land in the fog behind them.
   - Nothing is copied where the best spot differs by more than 0.09, or over an edge in the fill.
4. Grain: the median difference of a pixel to its 4 neighbors, around the hole and in the fill; what is missing is added as noise, at most 0.03, and less where detail was copied.
5. A patch is a JPEG of the box around the brush, at most 1600 pixels long, and a PNG mask with a soft edge. Patches are laid on in the order they were made: `c = mix(c, patch, mask)`.

The model is in `native/repair-model/`, not in git. Its source and license are in `native/Repair-LICENSE.txt`.

**Generate:**
1. The model, FLUX.2 klein 4B, sees twice the brushed area's longer side, at least 1024 photo pixels, made smaller to at most 1024 with sides that are multiples of 16. The brushed part is painted plain gray (128): shown the photo itself, the model puts the thing back.
2. It is asked, always with the same words (`native/fill/words.py`), to take the gray shape away and show the empty background. The words are kept as the text model puts them out (`Fill-words.bin`), so that model, another 8 GB, isn't needed. 4 steps, no guidance; the number of the request is the seed, so Try again gives another result.
3. The model shifts all colors a little. The difference to the photo in a ring of 10 pixels around the hole, leaving out differences of 0.2 and more, is spread over the inside by averaging down to 2 pixels and back up, smoothed, and added.
4. Grain and patch as in Quick, steps 4 and 5. No detail is copied.

`phos-fill` (`native/fill/`) runs the model with MLX in 8 bits, in a program of its own: ending it is how Cancel works and how the memory comes back. It talks to Phos through its input and output only; the format is at the top of its `main.swift`. The Swift package computes positions and step numbers in 32 bits, which made everything after them 32 bits too; `Narrow` in there undoes that. On two photos its results differ from the authors' Python by 0.4 to 0.5 of 255 on average.

## Glow: bloom and halation

Settings `bloom` and `halation`, not in the mockup. In linear light (gamma 2.2), on the finished color of step 16, so a film or LUT works on a photo that already glows; vignette and grain come after.

1. What spreads is the light of bright parts: `E = c^2.2 · ss(.55, 1, max(R, G, B)) · 2^(stops/2)`, where `stops` is how far above white it was, at most 3. For halation one number: `e = .6 R + .35 G + .05 B` of that.
2. Of the whole picture, drawn with the photo's long edge at 1,024 pixels, and of what lies beside a crop. Blurred three times, by .0035, .011 and .035 of the photo's long edge: `near`, `mid`, `far`.
3. `add = bloom · (.2 near + .4 mid + .4 far)`, plus `halation · 2 · (1, .22, .03) · max(0, .65 near + .35 mid − e)`. Taking away the spot's own `e` leaves only the surroundings of bright parts: inside them no color changes.
4. `L = L + (1 − L) · (1 − e^(−add))`, which nears white without reaching it.

Code: `glow_light`, `glow_add` and `spread_glow` in `native/render.m`.

## Depth: light, fog, lamp and rays

They all need the depth map; without one they are left out.

Depth light is brightness and warmth for what is near and far. Settings `nearLight`, `farLight`, `nearWarm`, `farWarm` (−100 to 100) and `reach`, `softness` (0 to 100, default 50; a preset's strength leaves these two alone).

**The map** (`native/depth.m`), made once per opened photo, thumbnail and export:
1. If the file holds a depth map from the camera (iPhone Portrait photos and some others), that one is used: turned upright, gaps filled. Not when its shape doesn't match the photo, a fifth or more is missing, or everything is so far off that it is flat (range under 0.05 in 1/m). Thumbnails come without the file, so they always use the model. Otherwise the whole photo is squeezed to 518 × 392, whatever its shape, and goes through Depth Anything V2 Small with Core ML. Squeezing worked better on portrait photos than borders, which gave bright strips at the edges.
2. The result is stretched so that its 1st and 99th percentiles become 0 (far) and 1 (near).
3. A guided filter with the photo's colors as guide, on a copy at most 1024 px long: radius long edge ÷ 100, epsilon 0.0004. What is kept is the filter's four factors per spot, not the depth. The shader applies them to the photo's own pixels, so edges are sharp at every size.

**In the shader**, on step 7's linear `L`:
- `d = clip(a.rgb · source + a.a)`; `half = .02 + .48·softness`; `mid = 1 + half − reach·(1 + 2·half)`; `n = ss(mid − half, mid + half, d)`
- `ev = 2·mix(farLight, nearLight, n)`; `w = mix(farWarm, nearWarm, n)`
- Blown-out parts are held back: `keep = 1 − .85·ss(.7, 1, lum(source))`; `w *= keep`, and `ev *= keep` when negative. Without it white skies turn flat gray and suns get a green rim.
- `L *= 2^ev · (1 + .38w, 1 + .03w, 1 − .42w)`. Where the largest channel then passes `knee = max(.7, what it was)`, all three are scaled so that it nears 1 without reaching it.

**Fog.** Settings `fog` and `fogStart` (0 to 100, default 0 and 20). The map is about 1 ÷ distance, so `x = .07 / (d + .07)` is distance again; `from = .065 + .6·fogStart`; `x = clip((x − from)/(1 − from))`; `L = mix(air, L, e^(−3·fog·x))`. `air` is the average color of the far parts (weight `(1−d)⁴`), 40% toward gray and 35% toward white. Fog comes before exposure and depth light, which therefore also change it.

**Low clouds.** Settings `cloud` and `cloudHeight` (0 to 100, default 0 and 50; not in the mockup). Banks of cloud, followed along the line of sight in 28 steps from where fog starts to the thing seen there, so that near things stand before them.
- A place is `(across·t, up·t, t)`, `t` being distance as for fog; across and up are in long edges from the middle of the photo, up less `cloudHeight`. Up is up in the picture as turned and straightened, with perspective as it is in the middle of the photo; cropping, size and flipping don't change the clouds.
- How thick it is there: four sizes of smooth noise, wider than high and drawn out along the line of sight, less `.2·e²`, where `e` is the height over .1 above the middle or .055 below: flat undersides, loose tops. More clouds also means more cover.
- Its light runs from about `air` to a white made from it, by how much cloud is just above.
- Fog lets go by up to 70% where there are clouds as well: it gathers in them. Clouds dim the lamp as fog does.

**Lamp.** Settings `lamp` (0 to 100), `lampWarm` (−100 to 100, default 40), `lampSpread`, `lampDepth`, `lampX`, `lampY` (0 to 100; percent of the photo before turning and cropping). Lengths are in long edges, and near to far is taken as 0.45 of one.
- The surface's direction comes from the map's slopes, taken from the side of each spot where depth changes least, so outlines don't count as walls.
- `light = facing · (1/(1 + (distance/range)²))² · (1 − .6·shadow)`, `range = .06 + .9·spread²`. Shadows look for something in the way in 16 steps to each of 6 places on the bulb. Light ends where depth is within 1 to 8% of endlessly far, so sky and mountains stay dark.
- What is added: `L before exposure ÷ (.9·surrounding brightness + .12) · .5 · color · lamp · 9 · light`, dimmed by fog. It is added after exposure and depth light, so a darkened scene can be lit.

**Light rays.** Settings `rays` (0 to 100), `raysShadows` (0 to 100, default 0; below), `raysWarm` (−100 to 100, default 0), `raysLength` (0 to 100, default 50), `raysX`, `raysY` (−50 to 150; percent of the photo before turning and cropping, so also outside it) and `raysPlaced` (0 or 1; not in the mockup).
- Until they are placed they come from the photo's own light, found when the map is made (`sl_light_find`): of 64 blocks along the long edge the one that is brightest, itself and around it, less for near ones and low ones, more for warm ones, then the middle of those about as bright near it. Their color is that of the bright, not burnt-out light around it.
- `open`: the average of 40 places from the spot to the light, `(1 − ss(.04, .22, depth)) · (.3 + .7·ss(.4, .95, brightness ÷ the light's))`, 1 outside the photo. If the light is itself in the photo, as a window is, depth counts from there. Each place is looked at in a copy as coarse as the steps are long.
- `beam`: three sizes of smooth noise by direction from the light.
- `a = rays · 1.6 · color · open^1.5 · beam · e^(−distance/(.12 + 1.1·length²))`, less before near things (down to 35%) and in the sky (60%). `L = mix(L, 1, 1 − e^(−a))`, after the lamp.
- **Shadows** (`ray_shadows`). `shape.w` is 1 ÷ distance, in which straight lines stay straight and the sun is at 0. So the way from a place to the light is a line from `(x, y, w)` to `(light, 0)`, followed in steps that are each as much farther off as the one before. Something is in the way where `shape.w ÷ the line's w` is just above 1 (1.02 to 1.5: things count as thin). It only counts after a gap, or all that faces the camera would be in its own shadow, and not within 1 to 3% of the long edge, where outlines are too rough.
  - On what is seen: 32 steps to each of 6 places on the light, seen in a softer copy of the map the farther off. `L *= 1 − .7 · raysShadows · dark · min(1, 2·rays)`, before exposure, 60% less where burnt out; not on the sky (depth below 1 to 6%).
  - In the air: 20 steps from each of 6 places between the camera and what is seen; `a *= 1 − .9 · raysShadows · dark`.

A preset's strength changes fog, low clouds, lamp and light ray brightness, not where they are or their color.

The model file is in `native/depth-model/`, with its source and license.

## Differences from the mockup

- **Size.** Steps 2, 3 and 19 work in pixels, and the mockup's photos are only 1300 px long. The app scales their pixel distances by `long edge of the image being processed ÷ 1300`, so preview and export match, and ties grain to the photo, not the screen.
- **Precision.** The mockup uses 8-bit input and a 256-step curve. The app uses 16-bit float textures and a finer curve.
- **Same code everywhere.** Preview, thumbnails, tiles and export share one implementation. Exports are drawn in strips.

## Presets

The 16 built-in ones are in `fixtures/presets.json`: Color (Clean Daylight, Golden Hour, Coastal Cool, Deep Greens, Soft Pastel), Film (Warm Negative, Faded Slide, Cross Blue, Expired Roll), Black and white (Silver, High Contrast, Soft Gray, Red Filter), Mood (Rain City, Low Key, Matte Evening).

A preset has settings and a curve, a look, or both. Applying one at strength `s` (0–1):

- **With settings:** all settings go back to default, then the preset's values are set to `value × s`, rounded to two decimals. Hues aren't scaled. Each curve point becomes `[x, x + (y−x)·s]`.
- **With a look:** it replaces the photo's look, at `amount × s`.
- **With only a look:** existing settings and curve stay. The look sits on top.
- **Without a look:** an existing look stays.
- **Crop, straighten, perspective, rotate, flip, repairs and masks never change.**
