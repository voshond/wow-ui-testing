# wowproof

Visual proof for World of Warcraft addon tests. wowproof takes the frame tree
of a mocked client and renders it to PNG and an HTML contact sheet. Its default
quad backend paints with its own rasteriser and needs LuaJIT, FreeType and
ImageMagick (see the backend table under Use). ImageMagick also converts `.tga`/`.blp` textures.

It never touches a widget directly. Everything goes through an **adapter**, so
any mock (or any other frame model) can be rendered by writing one.

## Use

```lua
package.path = "./?.lua;./?/init.lua;" .. package.path
local Proof = require("wowproof")
local MockState = require("wowproof.adapters.mock_state")

local proof = Proof.New({
	adapter = MockState({
		isSecret = Mock.IsSecret,
		reveal = function(value) return value.secretValue end,
		objects = function() return Mock.objects end,
		globals = _G,
	}),
	outDir = ".proof",
	assets = {
		textures = function(path) return "MyAddon/Media/Glow.tga" end,
		fonts = { dirs = { "MyAddon/Fonts" }, family = function(path) return "Roboto", 700 end, default = "Roboto" },
	},
})

proof:Snapshot(MyFrame, "player-frame", { pad = 8, scale = 2, debug = false })
proof:Sheet()
```

| Backend | Selected by | Writes | Needs |
| --- | --- | --- | --- |
| `quads` | default | `<name>.png` and `<name>.quads.txt` | LuaJIT, FreeType (`libfreetype.so.6`), ImageMagick |
| `svg` | `backend = "svg"` or `WOWPROOF_BACKEND=svg` | `<name>.svg`, and `<name>.png` with `png = true` | `rsvg-convert` (librsvg) and fontconfig for the PNG |

The option wins over `WOWPROOF_BACKEND`. The quad backend paints a flat quad
list with wowproof's own rasteriser. It takes the glyphs from the `.ttf` files
in `fonts.dirs` (the file the font path names, else the one whose name has
the family and weight `fonts.family` returns), and writes the quad list to
`<name>.quads.txt` as the readable output for diffs. It always writes the
PNG; `png` applies only to `svg`. Without LuaJIT or FreeType, `Proof.New`
prints one warning to stderr and uses `svg`.

The `svg` backend gets no new features: masks, blend modes, rotation, shadows,
outlines, wrapping and "..." truncation exist only on `quads`. It goes away in the next minor
release; see `docs/research/raster-backend.md`.

Text is measured once, by `wowproof.text`: it lays out a font string with
the real font's advances and kerning at the device pixel size it draws at
(the font height times the snapshot scale times the region's effective
scale), wraps it at its width, and stops at `SetMaxLines` and the region
height. A cut last line and a line wider than its region end in "...", as in
the client; the measured width stays the text's. The layout gives the
intrinsic size of font strings without a size (with LuaJIT), and the quad
backend draws its glyphs at the layout's positions: the shadow first, at its
offset and colour, then `OUTLINE` and `THICKOUTLINE` as FreeType strokes of
0.75 and 1.5 UI units, then the glyphs, inside the region's width.
wowmock's string getters read the same layout.

Font paths resolve to `.ttf` files in this order: the file of the same name
in `fonts.dirs`, then `fonts.source(path)` (default:
`wowproof.sources.game_fonts` for the build `clientdata/forever.json` pins,
which fetches the client's own `Fonts\` files through wago.tools once and
caches them in `.proof-art/fonts-<build>/`), then the file whose name has the
family and weight `fonts.family` returns. Blizzard's fonts are not ours to
commit; keep the cache out of version control.

```lua
local gameFonts = require("wowproof.sources.game_fonts")({ build = "1.60.1.71427", dir = ".proof-art" })
assets.fonts = { dirs = { "MyAddon/Fonts" }, source = gameFonts }
```

`settle = function(layout, region)` (optional) runs after layout and before
painting, after the adapter's own `Settle`. It lets the host update state
that depends on resolved sizes. If the PNG write fails (ImageMagick on
`quads`, `rsvg-convert` on `svg`), the snapshot raises an error instead of
writing an empty PNG.

The mock adapter settles backdrops itself: like the client's
`OnSizeChanged`, every `BackdropTemplate` frame sets its texture coordinates
again for the size the layout gives it. A host that copied a
`SettleBackdrops` hook (the `BackdropGeometry` proxy around
`BackdropTemplateMixin.SetupTextureCoordinates`) drops it and the `settle`
option. Leaving it in does no harm: it sets the same coordinates a second time.

`display = { width, height }` (optional) is the physical screen in device
pixels. Like the client, the screen is then 768 UI units high (and
`width * 768 / height` wide), and the snapshot draws at `height / 768` device
pixels per unit unless `scale` is set. Set the UI scale as the client does,
with `UIParent:SetScale(uiScale)` in the scenario.

Texture edges snap to device pixels at the snapshot scale, as in the client,
so a one-unit border stays a sharp line of whole pixels at any UI scale. A
region opts out like `SetSnapToPixelGrid(false)` (the adapter's
`SnapsToPixelGrid`). The view starts on a device pixel. Lines and text
don't snap.

Snapshot options: `pad`, `scale`, `background`, `debug` (a red border
around each drawn region and a green dot on each of its anchor points) and
`tree` (also write `<name>.tree.txt`, the frame tree with resolved rects;
`wowproof.tree` formats it). The entry lists `gaps` when the adapter has
`Gaps`: the unimplemented calls in the region's tree, counted by name.

To run named scenarios and get a contact sheet with failures included, use
`require("wowproof.runner").Run({ proof = proof, scenarios = { { name, build } }, filters = arg })`.
`overrides` (snapshot options for every scenario), `prepare(region, scenario)`
(runs between build and snapshot) and `sheet = false` serve one-off renders.
`cli.lua` is the command line around it, reading a host config's `proof`
section; the library README's "Rendering for agents" describes it.

## Adapter contract

An adapter is a table of functions over the host's region objects. Values
must be plain Lua values. Unwrapping secrets or other host-specific values is
the adapter's job.

| Function | Returns |
| --- | --- |
| `Parent(r)`, `Children(r)` | the parent region or nil; children in creation order |
| `Order(r)`, `Type(r)`, `Name(r)` | creation index; `Frame`, `StatusBar`, `Texture`, `FontString`, …; a name or nil |
| `Points(r)` | `{ point, relativeTo, relativePoint, x, y }` entries, or `{ all = true, relativeTo }` |
| `Size(r)`, `Scale(r)` | width, height; own scale |
| `Shown(r)`, `Alpha(r)`, `IgnoresParentAlpha(r)` | own shown state; own alpha; boolean |
| `Strata(r)`, `Level(r)`, `Layer(r)` | strata or nil (inherited); frame level; draw layer and sublevel |
| `Texture(r)` | `{ color, vertexColor, file, atlas, gradient = { orientation, from, to }, blend, desaturated, desaturation, slice, texCoords, rotation, rotationPoint, wrapH, wrapV, tileH, tileV, sliceMode }` (`atlas` only while the texture shows it; `texCoords` has 4 values or the 8 corner values of `SetTexCoord`, and set after `SetAtlas` they are file coordinates, as in the client; `rotation` is `SetRotation`'s radians and `rotationPoint` its `{ x, y }`, nil for the centre; `wrapH` and `wrapV` are `SetTexture`'s wrap modes, nil for `CLAMP`; `tileH` and `tileV` are `SetHorizTile` and `SetVertTile`, nil to follow the atlas; `sliceMode` is `STRETCHED` (nil) or `TILED`). Mask textures and lines answer it too |
| `Bar(r)` | nil, or for status bars `{ min, max, value, orientation, reverse, fillStyle, rotatesTexture, color }`: `value` is the one to draw now (a `SetTimerDuration` bar's for the host clock's time); `fillStyle` is `STANDARD` (nil), `STANDARD_NO_RANGE_FILL`, `REVERSE` or `CENTER`; `rotatesTexture` runs a vertical bar's texture bottom to top |
| `Text(r)` | nil, or for font strings and edit boxes `{ text, font, size, flags, color, justifyH, justifyV, wordWrap, nonSpaceWrap, maxLines, spacing, shadow = { x, y, color }, insets }` (`shadow` nil for none; `insets` `{ left, right, top, bottom }` for edit boxes only) |
| `FillOf(r)` *(optional)* | the status bar whose fill texture `r` is; the fill then gets its rect and texture crop from the bar value, over any texture coordinates of its own |
| `ClipsChildren(r)` *(optional)* | whether the frame clips its children (a scroll frame always does in the mock adapter) |
| `ThumbOf(r)`, `Slider(r)` *(optional)* | the slider whose thumb texture `r` is; nil, or for sliders `{ min, max, value, orientation }`. The layout puts the thumb at the value's share of the slider, from the left or from the top, centred across |
| `Hovered(r)` *(optional)* | whether the mouse is over frame `r`; its `HIGHLIGHT` layer draws only then. Without it nothing is hovered |
| `SnapsToPixelGrid(r)` *(optional)* | false for a texture that keeps fractional edges (`SetSnapToPixelGrid(false)`) |
| `IgnoresParentScale(r)` *(optional)* | whether `r`'s scale ignores its parent's (`SetIgnoreParentScale`) |
| `Settle(layout, root)` *(optional)* | runs before the host's `settle`: updates host state that depends on resolved sizes (the mock adapter's sets backdrop texture coordinates) |
| `Key(r)` *(optional)* | the key that holds `r` on its parent (`Background`), to name unnamed regions in the tree and debug overlay |
| `Gaps(r)` *(optional)* | the names of calls on `r` the host recorded but did not implement, one per call |
| `Masks(r)` *(optional)* | the mask textures added to texture `r` (`AddMaskTexture`), in the order they were added; an empty list or nil for none |
| `NamedColor(name)` *(optional)* | `{ r, g, b, a }` for a `\|cnNAME:` colour code, or nil to keep the current colour |
| `Line(r)` *(optional)* | nil, or for lines `{ startPoint, endPoint, thickness }`: each end `{ point, relativeTo, x, y }` (`relativeTo` nil for the parent) or nil while unset; `thickness` in the line's units, 1 by default |
| `Transform(r)` *(optional)* | nil, or the animations playing on `r` as `{ x, y, scaleX, scaleY, origin, rotation, rotationOrigin }`: translation in `r`'s units, scale around `origin` (`{ point, x, y }`, the centre when nil), and `rotation` in radians (counterclockwise) around `rotationOrigin`. Translation and scale move the rects of `r` and its children; rotation turns the quad of `r` itself when it is a texture or line |
| `Model(r)` *(optional)* | nil, or for model frames (`Scene.MODEL_TYPES`) `{ unit, file, displayId, creatureId, zoom, modelAlpha, desaturation }`; all sources nil once cleared |
| `Minimap(r)` *(optional)* | nil, or for `Minimap` frames `{ mask }`: the file its map draws through (`SetMaskTexture`, else `Scene.MINIMAP_MASK`) |
| `Cooldown(r)` *(optional)* | nil, or for `Cooldown` frames `{ start, duration, modRate, now, reverse, drawSwipe, drawEdge, swipeColor, swipeTexture, edgeTexture, edgeColor, edgeScale, hideCountdownNumbers, countdownFont }`: `start`, `duration` and `now` in seconds on the host clock (`now` the time the cooldown shows: the clock's, or the time it paused); `swipeColor` and `edgeColor` `{ r, g, b, a }` or nil; `swipeTexture` and `edgeTexture` file paths or nil; `countdownFont` `{ file, size, flags }` or nil for the default |

`wowproof.scene` validates adapters and lists the strata and draw-layer order.
`wowproof.adapters.mock_state` covers mocks that keep widget state in
`obj.__state` and unimplemented calls in `obj.__calls`. Its `Gaps` needs the
mock's implemented methods: `methods = Mock.Methods`, taken from a loaded
`wowmock` when not given. Calls the adapter itself reads back
(`SetDrawLayer`, `SetJustifyH`, ...) don't count as gaps.

## What it draws

- **Layout:** anchors (single point plus size, two-point stretch, all points), offsets, scale and clipping.
  The content is cropped to the snapshot region, everything it draws, and the screen.
- **Paint order:** strata, then frame level, then draw layer, then sublevel, then creation order.
  Effective alpha and visibility are honoured. The `HIGHLIGHT` layer draws only while its frame is hovered
  (`Hovered`; `Mock.SetHovered` in a scenario).
- **Textures:**
  - colour and gradient textures
  - Blizzard's white textures, drawn as solid colour
  - resolved image files, tinted by vertex colour, including nine-slice (margins in texels,
    scaled with the region, the middles stretched or repeated in the `TILED` slice mode) and
    texture coordinates (crops, mirrors, rotations and tiling beyond 0–1, such as backdrop edges)
  - atlases, cropped to their sub-rectangle; later texture coordinates map into it
  - tiling textures (`SetHorizTile`, `SetVertTile`, and atlases whose `tilesH` or `tilesV` is set
    in the atlas table) repeat at one texel per unit of the region
  - `SetRotation`, on the quad backend: the shown texture coordinates turn
    counterclockwise around the rotation point (the centre by default), in
    texture space as in the client, so a non-square texture skews. Past what
    it shows, a rotated texture stretches its edge texels, unless it repeats.
    The SVG backend tiles it instead
  - anything else as a dashed placeholder titled with its path or atlas name
  - masks, on the quad backend only: each mask multiplies the texture's alpha by its own
    image's alpha over the mask's rect. A mask whose image can't be loaded falls back to
    an anti-aliased ellipse for the client's round mask files (`Scene.CIRCLE_MASK_FILES`)
    and to its plain rect otherwise. Outside its rect a `CLAMPTOBLACK…` mask hides the
    texture, a `REPEAT` mask repeats and any other mask stretches its edge
  - blend modes and shading, on the quad backend only: `BLEND` draws over, `ADD` adds,
    `MOD` multiplies, `ALPHAKEY` draws opaque where alpha is above 0.8 and nothing
    elsewhere, and `DISABLE` draws opaque. A desaturated texture greys by luma
    (0.299, 0.587, 0.114) at its `desaturation`. A gradient multiplies the texture by
    its corner colours; the SVG backend fills the gradient in place of a file texture
- **Lines:** a quad from the start point to the end point, `SetThickness` across, with
  U running from start to end. It draws like a texture (colour, gradient, image, vertex
  colour, masks). A line without both ends or with no thickness draws nothing. Ends are
  butt ends, so a path of lines shows notches at its joints, as in the client. The SVG
  backend fills it with one colour, and with the placeholder colour for an image
- **Models:** `PlayerModel` and the other model frames through `assets.models(info)`, which gets
  the adapter's `Model(r)` and returns a texture path (resolved through `assets.textures`),
  `{ file, texCoords }`, or `{ path, texCoords }` for a local image used as is. The image covers the frame (centre-cropped to its aspect) at the frame's
  alpha times the model alpha, desaturated by the model's desaturation. Without art it's a dashed
  placeholder titled `model: <unit>`; a cleared model draws nothing.
- **Cooldowns,** on the quad backend only: from the adapter's `Cooldown(r)`, the swipe darkens the
  remaining share of the duration, clockwise from 12 o'clock behind the hand (the elapsed share with
  `SetReverse`), in the swipe colour (`CooldownFrameTemplate`'s black at 0.64 by default) over its
  swipe texture, clipped to the frame. The edge is the edge texture on a frame-sized quad turned to the
  hand (the classic `Interface\Cooldown\edge` when its art is missing, else a thin gold line). The countdown number (`12`, `3m`, `2h`, `1d`, rounded up)
  draws centred in the countdown font. A finished, cleared or zero-length cooldown draws nothing.
- **Minimap,** masked on the quad backend only: from the adapter's `Minimap(r)`, the map is one
  plain colour (`Paint.MINIMAP_COLOR`) through the mask file. It is round for the client's round
  masks (`TempPortraitAlphaMask`, `Textures\MinimapMask` by default) and square for a solid file
  (`Interface\Buttons\WHITE8X8`). Like the client, the mask leaves the Minimap's child frames whole.
- **Sliders and edit boxes:** a slider's thumb texture at its value, and an edit box's text inside
  its text insets, left-justified, one line centred or a multi-line box from the top.
- **Status bars and text:** status bar fills by value, with the texture cropped like the client (reverse, vertical, rotated, `CENTER`), and font strings with justification, outline, shadow, wrapping, "..." truncation and the escapes `|c`, `|cnNAME:`, `|r`, `|n`, `||`, `|4singular:plural;`, `|H` links, `|K` strings and `|T`/`|A` icons (the SVG backend draws one line per string, without "...", shadow or stroke).

Rendering is deterministic: the same scene gives the same quad list (the same
SVG on `svg`).

## Blizzard art

`wowproof.sources.wow_ui_textures` resolves `Interface\...` paths to PNGs from
the public [Gethe/wow-ui-textures](https://github.com/Gethe/wow-ui-textures)
mirror. It fetches only the files a render asks for, matches names
case-insensitively and caches everything under one pinned commit. Keep the
cache out of version control. It needs `curl` and `jq`.

```lua
local art = require("wowproof.sources.wow_ui_textures")({
	ref = "d23deaf8f44a7d280dc974a5c9d5321c013db59b",
	dir = ".proof-art",
	fetch = true,
	token = os.getenv("GITHUB_TOKEN"),
})
assets.textures = function(path) return ownTexture(path) or art(path) end
```

Files the commit lacks are remembered in `missing-<ref>.txt` and never
requested again.

The mirror stops at 10.0, so newer art (most atlas sheets) comes from
`wowproof.sources.wago_casc`. It resolves client file IDs to PNGs through
[wago.tools](https://wago.tools)' CASC download, pinned to one client build.
`wowproof.blp` decodes the BLP2 files (uncompressed, palette and DXT1/3/5),
and ImageMagick writes the PNG. It caches under `<dir>/casc-<build>/`.

`assets.atlases` maps an atlas name to `{ file, width, height, left, right,
top, bottom, tilesH, tilesV }`, the fields of `C_Texture.GetAtlasInfo`, with
`file` resolved through `assets.textures`. `wowproof.sources.atlas_table`
wraps a plain table and looks names up case-insensitively, like the client.
Ship a pinned subset of the atlas table with the host so renders stay
deterministic and work offline.

```lua
local files = require("wowproof.sources.wago_casc")({ build = "1.60.1.70888", dir = ".proof-art" })
assets.textures = function(path) return ownTexture(path) or art(path) or files(path) end
assets.atlases = require("wowproof.sources.atlas_table")(pinnedAtlases)
```

Tiling atlases draw once, not repeated, and flipbooks show their whole sheet.

Models can't be rendered without the client, so a host maps them to stand-in
art. `wowproof.sources.remote_dir` copies named files once from a private
folder (`host:/dir` over `ssh`, an `https://` URL, or a local folder) into a
cache, for example in-game captures that must not live in the repository:

```lua
local captures = require("wowproof.sources.remote_dir")({ remote = "nas:/srv/captures", dir = ".proof-art/captures" })
```

A race portrait for player units, from the mirror:

```lua
assets.models = function(info)
	if info.unit then return { file = "Interface\\CharacterFrame\\TemporaryPortrait-Male-Human", texCoords = { 0.14, 0.86, 0.14, 0.86 } } end
end
```

## Tests

`spec/` holds busted-style specs (`describe`/`it`/`assert.*`) that need
nothing but this package. `spec/package_spec.lua` also fails if a file here
mentions the addon that hosts it.
