# Notes on Blood

What isn't obvious from Blood's own docs, for the pinned version, **0.0.26**. The rest is in `blood guide`, `blood show NAME`, and `~/.blood/default/share/skill/` (`SKILL.md` and the `.sig` files with every signature).

## Installing and upgrading

Ask the user first. Download, read, then run:

```sh
curl -fsSLO https://github.com/anomalyco/blood/raw/HEAD/tools/install/install.sh
less install.sh
sh install.sh
export PATH="$HOME/.blood/bin:$PATH"
```

`HEAD` installs the newest release; `blood toolchain use 0.0.26` goes back to the pinned one. `blood rewrite --to X.Y.Z` previews an upgrade, and `--apply` changes the files. Blood is pre-alpha: releases come nearly every day, nothing stays compatible before 1.0, and its ownership checker has known gaps.

## Limits met so far

- `upload_image` has 256 slots for the whole window. Thumbnails share them, see `src/thumbs.blood`; the Edit screen and preset tiles use external slots instead.
- A closure that captures something can't be stored, and a callback's own failures can't be caught by the function it is passed to: handle them inside the callback.
- Function names are shared by all files, tests included. `priv` only hides them.
- A package can't contain symbolic links, so Swift's build cache for `safelight-fill` is outside the project.
- Native files have to be listed under `c_sources` in `package.blood`, and native functions start with `sl_`.
- Foreign keys are off in `bsqlite`.

## Mac code

Objective-C files with C functions, `native/safelight.h`: plain C types and numbers, no objects crossing over. Results from other threads go into a queue that Blood empties (`sl_next_event`).

- Photos has no read-only access level, so "never write" is our rule to keep. The one `performChanges` is in `sl_delete_photos`; see rule 1 in `AGENTS.md`.
- Photos has no public photo title, only the filename, which takes about 1.2 ms each to read.
- Sign with the same certificate every time, or macOS asks for Photos access again. Start the app with `open`: run from a terminal, macOS may ask on behalf of the terminal.
- `tccutil reset Photos local.safelight.app` brings the question back. Always include the bundle id; without it, every app on the Mac is reset.
