# What two WoW UI simulators do that wowproof does not

Research from 2026-12-17. It compares `wowmock` and `wowproof` at v0.1.8 with
two simulators that render the WoW Forever UI outside the game:

- [UIForever](https://uiforever.com/app?flavor=forever), a closed-source
  simulator that runs in the browser.
- [Osso/wow-ui-sim](https://github.com/Osso/wow-ui-sim), a Rust simulator
  under GPL-3.0-only, read at commit `d980a92` and release v0.1.42.

The goal is a library that lets an agent put an addon into a chosen state and
render it close to the game, with no game client and no person testing by
hand. Both simulators are sources of ideas. This library depends on neither.

## Rules for using this research

- UIForever is somebody else's closed product. Describe its behaviour and
  write our own code. Copy none of its code.
- wow-ui-sim is GPL-3.0-only and this library is PolyForm Noncommercial. Copy
  none of its Rust, shaders, Lua or generated data.
- Everything here comes from reading code and docs. No UIForever code was
  run. wow-ui-sim rendered nothing, because it needs a WoW install.
- Claims marked "by the code" were not confirmed with a render.

## How to read uiforever.com

The site is a Vue app built with Vite. All code is minified JavaScript that
any browser downloads. The engine is one web worker of about 820 KB.

1. Fetch the page and find the entry script.

   ```sh
   curl -sL -A "Mozilla/5.0" "https://uiforever.com/app?flavor=forever" -o app.html
   grep -o 'build/assets/app-[A-Za-z0-9_-]*\.js' app.html
   ```

2. Fetch the entry script and list the chunks it names. Chunk names carry a
   content hash, so they change with every deploy.

   ```sh
   curl -sL -A "Mozilla/5.0" https://uiforever.com/build/assets/app-BRO5b6Xb.js -o app.js
   grep -o 'assets/[A-Za-z0-9_.-]*\.js' app.js | sort -u
   ```

3. Fetch the chunks that matter. Each chunk lists further chunks the same way.

   | Chunk | What it holds |
   | --- | --- |
   | `SimulatorPage-*.js` | The simulator page, the setup and addon API calls |
   | `workspace-*.js` | The host: starts the worker, scenarios, screen sizes, 3D model loader |
   | `render-*.js` | The WebGL2 renderer on the main thread |
   | `background-*.js` | A separate WebGL world renderer behind the UI |
   | `textures-*.js` | The texture cache |
   | `HelpPage-*.js` | The help text, which states what is real and what is faked |

4. Find the engine. `workspace-*.js` names a worker entry under
   `/build/assets/`, and loads it from `/engine/` with the same file name.

   ```sh
   grep -o 'worker-entry-[A-Za-z0-9_-]*\.js' workspace-B5TaBu1m.js
   curl -sL -A "Mozilla/5.0" https://uiforever.com/engine/worker-entry-DVg9Zz3c.js -o worker-entry.js
   ```

   The entry is one line that imports `./worker-<hash>.js`. Fetch that file
   from `/engine/` too. It is the engine.

5. Format the files with any JavaScript formatter, for example `js-beautify`.
   Never execute them.

6. Search by strings. Minification renames variables but keeps strings, so
   these survive and work as an index:

   - WoW method names: `SetTexCoord`, `AddMaskTexture`, `SetStatusBarTexture`.
     Widget methods are registered per widget type by name.
   - Blizzard documentation table names: `SimpleTextureBaseAPI`.
   - Message types between worker and page: `draw`, `frameDone`, `setScenario`,
     `setCombat`.
   - German user interface strings and error messages.
   - Exports of the Lua VM: `_luaL_loadbuffer`, `_uif_taint_`.

7. Know what is missing. The worker loads `./scenario-<hash>.js` on demand.
   That chunk fakes the unit functions (`UnitHealth` and the rest) and was not
   read for this document. Game data is not in the JavaScript. The page asks
   `/api/flavors/<flavor>/package` for a base URL, and loads `manifest.json`,
   `framexml.zip`, `data/atlases.json`, `globalstrings.json`, `minimap.json`,
   `spells.json` and converted textures from there.

## UIForever

### Architecture

- **Lua.** Real Lua 5.1 compiled to WebAssembly with Emscripten. The C side
  is patched for taint, secure calls, a debugger and a profiler.
- **Blizzard UI.** The worker unzips `framexml.zip` into a virtual file
  system and loads it through a TOC loader. Frames, action bars and menus are
  the real Blizzard Lua and XML. Backdrops come from Blizzard's own
  `BackdropTemplate`.
- **Widgets.** About 750 widget methods are written in JavaScript, 83 of them
  as no-ops. An XML loader handles virtual templates, `inherits`, mixins and
  intrinsics.
- **Draw list.** On each tick the worker posts a flat array of quads. A quad
  is 36 floats: 4 positions, 4 UVs, 4 corner colours, a kind (quad or text
  run), a texture or text index, a blend mode and flags. Side tables hold
  textures, texts and masks.
- **Renderer.** WebGL2 with one shader. It batches quads by texture, sampler,
  blend mode and mask, renders at the game's physical resolution and
  composites to the canvas.
- **Art.** The browser decodes no BLP or TGA. The server converts textures.
  The manifest gives each texture's natural size and maps file IDs to paths.

### Behaviour worth matching

- **Layout.** Anchor resolution is lazy and cached per region. For each axis,
  two opposing edges define the size, then the explicit size, then the
  natural texture size or the measured text. The screen is 768 units high.
  Quad edges round to device pixels unless the region turns snapping off.
- **Clipping.** Done on the CPU. A clipped quad is cut and its UVs and
  colours are interpolated.
- **Paint order.** Frames sort by strata, level and creation order. Inside a
  level, regions sort by layer and sublevel, with textures before font
  strings. HIGHLIGHT draws on hover only.
- **Texcoords.** Always stored as 8 values. `SetRotation` turns the UVs
  around their centre and leaves the quad alone.
- **Blend modes.** BLEND, ADD, MOD, ALPHAKEY (discard below 224 of 255) and
  DISABLE, with premultiplied alpha.
- **Desaturation.** On or off, with luma weights 0.299, 0.587 and 0.114.
- **Masks.** The first usable mask of a texture multiplies its alpha over the
  mask's screen rect. A circular mask file becomes an anti-aliased ellipse.
- **Tiling.** Plain textures tile with a repeating sampler. Atlas textures
  tile as repeated quads, with a limit of 64 per axis.
- **Nine-slice.** Uses atlas slice data or `SetTextureSliceMargins`. Margins
  shrink in proportion when the rect is too small. Slice mode 1 tiles the
  centre and the edges.
- **Text measuring.** Real font files, measured per glyph with cached
  advances. One cached layout per font string feeds `GetStringWidth`,
  `GetStringHeight`, `GetWrappedWidth`, `GetNumLines` and `IsTruncated`.
- **Text layout.** Greedy wrap on spaces, per-character wrap with
  `SetNonSpaceWrap`, a line limit from `SetMaxLines` and from the region
  height, and "..." on the last line.
- **Text drawing.** Glyphs go into a 2048 px atlas. Outline width is
  `round(size / 14)` px and double for THICKOUTLINE. Shadow is a second pass
  at the offset. Escapes: `|c`, `|cn`, `|r`, `|n`, `|H`, `|T`, `|A`, `|K`,
  `|4`.
- **Status bars.** The fill rect shrinks and the UVs are cropped by the same
  share, so the texture is cropped and not squashed. Reverse fill, vertical
  orientation, `SetRotatesTexture` and the CENTER fill style work.
- **Cooldowns.** The swipe is a wedge fan, the edge is a rotated quad, and
  the countdown is an internal font string.
- **Animations.** Alpha, Translation, Scale, Rotation, RadialProgress and
  FlipBook apply, with order, delays, smoothing, REPEAT and BOUNCE.
- **Minimap.** Real map tiles drawn as clipped quads under an ellipse mask,
  with a rotated player arrow.
- **Scenarios.** Solo, dungeon, raid and custom, as JSON with bags, gear,
  auras, group and target.

### What it does not do

- 3D models and portraits. `SetPortraitTexture` sets a static race picture.
- Status bar smoothing and secret values.
- Path, VertexColor and TextureCoordTranslation animations.
- Font string rotation, `SetVertexOffset` and fractional desaturation.
- Minimap blips.

## Osso/wow-ui-sim

### What it is

- A native Rust simulator with its own Lua VM. It loads the real Blizzard UI
  and third-party addons, and renders with wgpu.
- `wow-sim screenshot --png` renders headless, with `--filter` for one named
  frame, `--crop`, `--exec-lua` and `--ui-scale`.
- `wow-sim run-tests <Addon>` runs Lua test files against the real UI. A
  Docker image and a GitHub Action wrap it.
- An `A_Admin` Lua API sets state. Each setter stores state and fires the
  matching event. It covers player, target, focus and party health and power,
  player buffs and casts, combat, zone and a manual clock.
- It ships a WoW Forever profile pinned to build 1.60.1.70707.

### What it does well

| Topic | wow-ui-sim |
| --- | --- |
| Text | Real shaping with the game's own fonts, wrapping, `SetMaxLines`, shadow and outline |
| Masks | In the shader, one mask per texture |
| Status bars | Cropped UVs with reverse, vertical and rotated fill |
| Rotation and lines | `SetRotation`, 8-value texcoords and `Line` regions |
| Blend modes | ADD, MOD and DISABLE |
| Cooldowns | Radial swipe in the shader and countdown text |
| Nine-slice, backdrops | Through Blizzard's own Lua |
| Debugging | A frame tree dump, a quad dump, and overlays for borders and anchors |

### Why it is not our render backend

- It needs a local WoW install for Blizzard UI files, textures and fonts.
  Without one, Blizzard art is missing and text metrics are wrong.
- The whole Blizzard UI always loads. No mode renders an addon alone.
- Auras and casts work on the player only. It has no absorbs, pet or boss
  units.
- By the code, the headless screenshot renders with the clock at 0, so a
  running cooldown shows fully covered.
- The minimap is a placeholder with no blips and no arrow.
- It draws no 3D portraits, does not truncate text with "..." and does not
  model pixel snapping.
- Its docs claim no determinism, and it has no golden-image tests.

## Gaps in wowmock and wowproof

Ranked by how visible the difference is. File references are to v0.1.8.

| # | Gap | Evidence |
| --- | --- | --- |
| 1 | Text width is guessed in three places with three formulas. Game fonts fall back to other faces | `wowmock/init.lua:714`, `wowproof/layout.lua:78`, `wowproof/paint.lua:533` |
| 2 | No wrapping, line limit, truncation or shadow. `|n` collapses to a space | `wowproof/paint.lua:626` |
| 3 | Mask textures never paint | `wowproof/scene.lua:22`, `wowproof/paint.lua:700` |
| 4 | Status bars squash the whole texture into the fill. `SetTimerDuration` is unused | `wowproof/layout.lua:93`, `wowmock/init.lua:623` |
| 5 | Cooldown state is stored and never drawn | `wowmock/init.lua:829` |
| 6 | `SetRotation` is stored and never drawn | `wowmock/init.lua:229` |
| 7 | `Line` regions have no rect and never paint | `wowmock/init.lua:580` |
| 8 | Desaturation is ignored on textures. ADD is drawn as screen and MOD is ignored | `wowproof/adapters/mock_state.lua:140`, `wowproof/paint.lua:328` |
| 9 | Animations have no effect. Flipbooks show the whole sheet | `wowmock/init.lua:591` |
| 10 | No pixel snapping. `GetEffectiveScale` returns the own scale. Scaled text keeps its size | `wowmock/init.lua:366`, `wowproof/paint.lua:629` |

Smaller gaps: `SetAtlas(name, true)` does not size the texture, `CreateTexture`
drops the sublevel argument, tiling atlases draw once, nine-slice margins are
unscaled, HIGHLIGHT always paints, a ScrollFrame does not clip by default, and
EditBox text is not drawn.

Two structural differences:

- **No Blizzard code loads.** `.client-source` feeds the API snapshot only.
  Templates are hand-written in `wowmock/templates.lua`. Both simulators load
  the real FrameXML from the same source this library already pins.
- **SVG limits the renderer.** `rsvg-convert` 2.63.4 ignores `textLength`,
  collapses newlines and has no additive blend. Both simulators paint a flat
  list of quads instead.

## What to adopt

All of it is written fresh in Lua, from behaviour.

1. One text measurer with real font metrics, shared by the mock and the proof.
2. Text layout: wrap, line limit, truncation, shadow.
3. Masks, cropped status bars, cooldown swipes, rotation, lines,
   desaturation and real blend modes.
4. A manual clock that drives timers, `OnUpdate` and animations, so a proof
   can sample any moment.
5. Pixel snapping on a 768 unit screen.
6. State setters that store state and fire the client's events, for every
   unit token.
7. One render command for agents, with a frame tree dump that shows resolved
   rects, and an overlay for borders and anchors.
8. A list per render of widget calls the mock did not implement, so a silent
   gap is visible.
9. Loading `Blizzard_SharedXML` from the pinned wow-ui-source, starting with
   `BackdropTemplate`.

Decisions taken with the owner:

- No game client is part of the workflow. The target is a render that is
  mostly accurate, about as close as UIForever gets.
- wow-ui-sim is not used as a second renderer, because it needs an install.
- 3D portraits stay stand-in pictures. Neither simulator draws them.

The work is tracked on the board "WoW addon platform" under the epic WAP-1.
