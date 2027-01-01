# Film

A film is a look that is worked out, not looked up: light falls on three layers, they develop, and the negative is printed. Code: the `film_*` kernels and `encode_film` in `native/render.m`. Files: `films/`, made by `scripts/make-films.py`, read by `src/films.blood`.

## What is done to a photo

Steps 1 to 16 of `image-pipeline.md` and the Bloom and Halation settings come first, vignette and the Grain setting after. In between, with lengths in thousandths of a millimeter on a frame 36 mm wide:

1. **Light.** A picture ready to look at has had its contrast raised and highlights bent, which film does by itself. `L = (−ln(1 − y) / k)^(1/1.4)`, with `k` so that gray, .184, stays. White ends about three stops above gray. What RAW files and gain maps have above white is added: `· 2^stops`.
2. **Layers.** `EXPOSE`, 3 by 3: how much of the red, green and blue light each layer catches. Blurred by `SOFT`.
3. **Halation.** `HALO` of the light comes back from behind the film, blurred by `HALO_SIZE`.
4. **Holding back.** Developing layers hold back each other and their surroundings: `x = log10(light / .184) − HOLD · out`, where `out`, blurred by `REACH`, is what each layer lets out. It makes colors purer and edges crisper.
5. **Developing.** The density of each layer, from its curve at `x`.
6. **Grain.** Random numbers that belong to a place in the picture, blurred by .3 `CLOUD`, times `GRAIN · 42.54 / pixel size`, and more where more has developed. `GRAIN` is what makers publish: how much density differs, measured through a hole 48 wide at density 1.
7. **Color.** A table from the three densities to the color seen. For a negative it holds the enlarger, the paper and the eye, worked out at 41 wavelengths.

The amount mixes the result with the photo. A film uses the light above white, so the photo no longer glows on an HDR screen, and JPEG exports have no gain map.

## Where the numbers come from

- **Measured:** sensitivity, dyes and curves of the color films and their papers, from spektrafilm's profiles. Tri-X's curve (D-76, 8 minutes), sensitivity and grain from Kodak F-4017, and its paper from Ilford's sheet.
- **Estimates:** `HOLD`, `HALO`, `CLOUD`, and the grain of the color negatives. No maker publishes them in this form. `HOLD` is the same for all negatives, and for all slides; `HALO` has two strengths, by how well the back of the film keeps light from returning.
- **Choices:** three quarters of a print's black counts as black, as in a scan. The lamp of the enlarger is set so that gray prints as gray, and slides are exposed so that it comes out as gray. Films made for lamps (200T and 500T) get the light of lamps, so white is white on them too. Cinema films are seen as a print of them, without the grading a movie gets.

spektrafilm's program is under the GPL and Phos is not: only its data is used here, under CC BY-SA 4.0, and its code was not looked at. Bloom (github.com/almonk/bloom), which does this too, was read beforehand; none of its code or data is used.

## The file

Text. Lines with `#` are notes, where the source and license are. `PHOS_FILM 1`, `TITLE`, then a line for each name in `FILM_PARTS` with its numbers, `CURVE_SIZE 128` and `COLOR_SIZE` n, 2 to 65. Then 128 rows of six numbers, for log exposures from −3 to 4: the density of each layer and what it lets out. Then n³ rows of red, green and blue, 0 to 1 in sRGB, with the density of the first layer changing fastest; each goes from 0 to its `TOP`.

`src/films_tests.blood` compares the shader with colors worked out by a separate Python program from the same files.

## Adding one

**To the app:** a line in `COLOR` in `scripts/make-films.py`, which writes the file, and one in `STOCKS` in `src/films.blood`. Never change the `id` of one: photos are saved with it. Add it to the table in `films/README.md`, and say what was changed in `films/CHANGELOG.txt`.

**Of your own:** write a file as above and import it.

In the database an imported film is a row of `look` with `dims` 4.
