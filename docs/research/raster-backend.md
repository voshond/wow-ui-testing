# Raster backend for wowproof: decision

Spike WAP-2, 2026-12-17. It compares the current SVG output, rendered by
`rsvg-convert`, with a prototype that paints a flat quad list in LuaJIT.

## Decision

wowproof paints a flat quad list with its own rasteriser. The SVG backend is
frozen and goes away one minor release after the quad backend became the
default (v0.2.0).

- `wowproof/quads.lua` is a paint backend. Paint order, clipping, texture
  coordinates, nine-slice, atlases and models stay in `wowproof/paint.lua`
  and are shared. Each quad has 4 positions, 4 texture coordinates, 4 corner
  colours, a blend mode, a clip rect and an image (a PNG path or a glyph
  bitmap). The corners use the client's `SetTexCoord` order.
- `wowproof/rasterize.lua` paints the quads into an RGBA buffer through LuaJIT
  ffi. It blends in sRGB like the client: `BLEND` is source over, `ADD` adds
  and `MOD` multiplies. It samples bilinearly and repeats texture coordinates
  beyond 0 to 1 unless the quad clamps them. Axis-aligned quads cover pixels
  exactly. Other convex quads (lines) and triangles (wedges) get their
  coverage from each edge's distance to the pixel centre, and their texture
  coordinates and colours from the inverse bilinear map or barycentric
  weights. Edges that two triangles of one fan share are hard, so the fan
  shows no seams.
- `wowproof/glyphs.lua` binds FreeType through ffi. Text uses the real `.ttf`
  advances, kerning, ascender and descender, and hinted glyph bitmaps at the
  device pixel size, snapped to the pixel grid.
- The adapter contract in `wowproof/README.md` does not change. A host selects
  the backend with `Proof.New({ backend = "quads" })` or
  `WOWPROOF_BACKEND=quads`.

## External dependencies

| Dependency | SVG backend | Quad backend |
| --- | --- | --- |
| LuaJIT | only for `.blp` textures | required (ffi) |
| `rsvg-convert` (librsvg) | required for PNG | not used |
| fontconfig | required, through a generated `fonts.conf` | not used |
| FreeType (`libfreetype.so.6`) | indirect, through librsvg | loaded through ffi |
| ImageMagick | `.tga` and `.blp` to PNG, atlas crops | the same, plus PNG decode to RGBA and the PNG write |

FreeType adds no package to CI. `imagemagick` already pulls
in `libfreetype6` on Ubuntu, and `freetype2` is a dependency of librsvg on
Arch. Ubuntu ships only the versioned `libfreetype.so.6` without
`libfreetype-dev`, so `glyphs.lua` loads that name when `freetype` fails.

Since v0.4.0 the SVG backend is gone, and `rsvg-convert` and fontconfig left
the requirements and the CI install line. ImageMagick stays. A later task can replace it with a PNG
decoder and encoder over zlib through ffi.

## What happens to the SVG output

1. Until v0.2.0: `svg` stays the default. It gets no new features. Text metrics
   (WAP-3), masks (WAP-5) and blend modes (WAP-9) are built on the quad
   backend only.
2. Done in v0.2.0 (WAP-23): `quads` is the default. `backend = "svg"` and
   `WOWPROOF_BACKEND=svg` still work for that minor version. Without LuaJIT or
   FreeType, `Proof.New` warns once and uses `svg`.
3. Done in v0.4.0 (WAP-32): the SVG backend and its `rsvg-convert` and
   fontconfig code (`Raster.SvgToPng`, `Raster.FontConfig`) are removed.
   v0.3.10 is the last release with SVG. `backend = "svg"` and
   `WOWPROOF_BACKEND=svg` make `Proof.New` raise an error, and so does a
   missing LuaJIT or FreeType. The `.quads.txt` dump next to each PNG takes
   the place of the `.svg` file as the readable output for diffs and debugging.

## Answers to the open questions

**May the renderer need LuaJIT everywhere?** Yes. `wowproof/blp.lua` already
needs it, the spec runner runs under LuaJIT, and the Lua 5.1 rule in
`AGENTS.md` is about what MagicMap loads through lupa (the API snapshot and its
contract). The renderer is never loaded that way. `AGENTS.md` now lists
`glyphs.lua`, `rasterize.lua` and `quads.lua` as the ffi files.

**Is one more system dependency acceptable in CI?** FreeType is not a new
dependency in practice (see above). The quad backend removes the
`rsvg-convert` dependency, so the total goes down.

## Evidence

The scenario is unit-frames' `player` proof (health, power, cast bar, a
portrait, two aura rows with outlined timers), rendered from the unit-frames
checkout with `WUT_DIR` pointing at this branch. Images are attached to WAP-2
and kept out of the repository because they contain Blizzard art.

### Comparison with the client

The only real client capture at hand is the in-game player frame crop used to
calibrate the portraits (aura timers, portrait, name, level and health). No
game client was run for this spike.

- Textures, bars, clipping and the portrait are the same in both backends.
  Pixels that differ by more than 12% are 1.2% of the `player` image, and all
  of them are text.
- Quad text is sharper than the SVG text: hinted glyphs on whole pixels, like
  the client. The SVG text is softer and sits on fractional positions.
- The quad `OUTLINE` (the glyph bitmap grown by 1 device pixel) is a little
  heavier than the client's outline. WAP-3 can tune it, or stroke the outline
  with FreeType's stroker.
- The SVG backend's text widths come from a per-character guess. For Roboto
  Condensed Medium at size 9 it is 11% to 16% too wide: "Flash of Light" is
  56.5 units by the guess and 49 by the font.

### Render time per scenario

Wall time of one `Snapshot` with warm caches (art, decoded images, glyphs), the
best of 5 runs on i9arch (i9-9880H), scale 2. Both columns include the shared
layout. The SVG column includes the `rsvg-convert` process; the quad column
includes the ImageMagick process that writes the PNG.

| Scenario | SVG (ms) | Quads (ms) |
| --- | ---: | ---: |
| player | 314 | 49 |
| player-dead | 294 | 47 |
| target | 266 | 119 |
| target-aura-text-anchors | 288 | 133 |
| targettarget | 147 | 17 |
| focus | 304 | 104 |
| pet | 67 | 12 |
| pet-portrait | 157 | 18 |
| workbench-player | 133 | 91 |
| workbench-window | 8000 | 906 |
| workbench-quick-settings | 6332 | 893 |
| workbench-window-profiles | 3287 | 3288 |

The quad backend is 2 to 9 times faster on unit frames and the big workbench
windows. `workbench-window-profiles` takes the same time in both, so its time
is in the shared layout, not in painting. A cold run of 16 scenarios takes
about the same time in both backends (4.5 s and 4.4 s), because decoding
images through ImageMagick the first time costs about what the SVG data URIs
cost.

## What the prototype does not do yet

- Word wrap, `SetSpacing`, shadows and `MONOCHROME` text.
- Tiling atlases still draw once, as in the SVG backend.
