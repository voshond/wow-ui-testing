# Blizzard templates from the pinned wow-ui-source: findings

Spike WAP-14, 2026-12-17. It checks how much of Gethe/wow-ui-source (branch
`forever`, the commit `clientdata/forever.json` pins, build 1.60.1.71427) the
mock loads as it is, so templates and mixins behave as in the client instead
of being hand-written copies.

## Status after WAP-28

All 317 files load (the survey shows 0 failing files), and `Mock.Install`
loads both addons by default. Causes 1 to 4 are fixed: the snapshot exports
the 66 Constants tables (300 values) and the enum metas the docs list, the
undocumented enums and constants have hand-written values, and the API
namespaces have stand-ins. From cause 6, `xml.lua` now builds `<Animations>`
and virtual `<AnimationGroup>` templates. The hand-written copies listed in
the recommendation are gone. Virtual `<Texture>` and `<FontString>` templates
and intrinsic frames are still WAP-31.

## Answer

The mock loads most of `Blizzard_SharedXMLBase` and `Blizzard_SharedXML`
today. With 12 engine stand-ins, 299 of the 317 files in those two addons
and their dependencies load. The real `BackdropTemplate` renders through
Blizzard's own `BackdropTemplateMixin` and `NineSliceUtil`. The cost is about
0.1 seconds per test process for all of SharedXML, and 3 ms for the backdrop
files alone.

The 18 files that still fail have 6 causes. Each cause is a small, separate
job (see [Follow-up work](#follow-up-work)). The real gap is behaviour, not
loading: of the 183 documented API functions that these files call, the mock
defines 44. A file that loads can still call a function the mock records as a
no-op.

## What this branch adds

- `wowmock/blizzard.lua` loads a Blizzard addon from
  `.client-source/forever/Interface/AddOns` through `wowmock.loader`. It reads
  the TOC directives that addon TOCs do not use: the `[Family]` and `[Game]`
  path placeholders, the per-file `[AllowLoadGameType]`,
  `[ExcludeLoadGameType]` and `[AllowLoadEnvironment]` tags, and
  `## Dependencies`. Forever is the `camelot` game of the `Mainline` family,
  in the `Global` (game) environment.
  - `Blizzard.Load(name)` loads the dependencies first, then the files, and
    raises the first error.
  - `Blizzard.Load(name, { survey = true })` runs each file under `pcall` and
    returns every failure.
  - `Blizzard.Load(name, { files = { ... } })` loads only the named files of
    the TOC, without dependencies.
  - `Blizzard.Install()` adds the engine stand-ins and every client enum from
    the API snapshot. `Mock.Install` keeps only the enums that its own code
    needs.
- `wowmock/xml.lua` applies `mixin=` and `secureMixin=` to frames and
  regions, the inherited template's first, before their content and scripts.
- `scripts/blizzard-survey.lua` loads addons file by file and prints the
  failures, the nil globals each Blizzard file reads, the documented API
  functions that the files call and the mock lacks, and the widget methods
  that the mock records without an implementation. `--json` writes it all.
- `spec/fixtures/blizzard/` renders the proof below
  (`luajit wowproof/cli.lua --config spec/fixtures/blizzard/wut.config.lua`).
- `spec/mock/blizzard_spec.lua` tests the TOC reader on a fixture addon, and
  the real `BackdropTemplate` when `.client-source` is present (CI syncs it).

Nothing from the checkout is committed.

## Which files load

`luajit scripts/blizzard-survey.lua` loads `Blizzard_SharedXMLBase` and
`Blizzard_SharedXML` with all their dependencies. The "before" column is the
mock without the engine stand-ins, as it was before this spike.

| Addon | Files | Load on the mock before | Load with the stand-ins |
| --- | --- | --- | --- |
| Blizzard_SharedXMLBase | 42 | 34 | 41 |
| Blizzard_SharedXML | 232 | 157 | 219 |
| Blizzard_Menu | 14 | 6 | 14 |
| Blizzard_Fonts_Shared | 11 | 11 | 11 |
| Blizzard_Narration | 6 | 3 | 5 |
| Blizzard_Colors | 4 | 2 | 3 |
| Blizzard_HelpPlate | 3 | 0 | 2 |
| Blizzard_ProjectConstants | 2 | 2 | 2 |
| Blizzard_LoadLocale, Blizzard_PrintHandler | 2 | 2 | 2 |
| Blizzard_ScriptErrors | 1 | 0 | 0 |
| All | 317 | 217 | 299 |

### Before: what the 100 failing files needed

One missing name breaks most files. `CreateFromMixins` and `Mixin` are
engine functions in the client, not Lua, so the mock had none.

| Name the file needed | Files |
| --- | --- |
| `CreateFromMixins` (engine), and the 4 files that copy it into a local | 56 |
| `GetCurrentEnvironment` (engine) | 10 |
| a mixin from a file that failed earlier (`EventFrameMixin`, `PortraitFrameMixin`, ...) | 13 |
| `CreateFramePool`, `CreateFramePoolCollection`, `EventRegistry` (from `Pools.lua` and `GlobalCallbackRegistry.lua`, which failed) | 6 |
| `Enum.ItemQuality`, `Enum.GameMode`, `Enum.CurrencyType` and 3 more enums | 6 |
| `AddSourceLocationExclude`, `CreateSecureDelegate`, `Mixin`, `C_Timer.NewTicker`, `C_Sound` | 5 |
| others (`Constants.LFG_ROLEConstants`, `PLAYER_FACTION_COLOR_HORDE`, `GetFinalNameFromTextureKit`) | 4 |

### After: the 18 files that still fail

| File | Error | Cause |
| --- | --- | --- |
| `Blizzard_ScriptErrors/Blizzard_ScriptErrors.lua` | `seterrorhandler` is nil | engine function |
| `Blizzard_SharedXMLBase/TextureUtil.lua` | `Constants.LFG_ROLEConstants` is nil | constants not in the snapshot |
| `Blizzard_SharedXML/SharedBasicControls.xml` | `GetFinalNameFromTextureKit` is nil | `TextureUtil.lua` failed |
| `Blizzard_SharedXML/Mainline/UIDropDownMenu.xml` | the same | the same |
| `Blizzard_SharedXML/ModelPreviewFrame.xml` | the same | the same |
| `Blizzard_SharedXML/MarchingAnts.lua` | `TextureKitConstants` is nil | the same |
| `Blizzard_Colors/Mainline/ColorManager.lua` | `Enum.ItemQualityMeta` is nil | `*Meta` enums |
| `Blizzard_SharedXML/AccountUtil.lua` | `Enum.BattleNetFriendLevelMeta` is nil | `*Meta` enums |
| `Blizzard_SharedXML/GameRulesUtil.lua` | `Enum.GameMode` is nil | enum not in the docs |
| `Blizzard_SharedXML/Shared/VASErrorLookup.lua` | `Enum.StoreError` is nil | enum not in the docs |
| `Blizzard_SharedXML/SharedColorConstants.lua` | `PLAYER_FACTION_COLOR_HORDE` is nil | database colours |
| `Blizzard_Narration/Blizzard_NarrationManager.lua` | `C_CVar.GetCVar` is nil | API namespace |
| `Blizzard_SharedXML/SmoothStatusBar.lua` | `C_Timer.NewTicker` is nil | API namespace |
| `Blizzard_SharedXML/Shared/InputIcons/InputDeviceIconSetManager.lua` | `C_InputInterfaceStyle` is nil | API namespace |
| `Blizzard_SharedXML/ScriptedAnimations/ScriptedAnimationEffects.lua` | `C_ScriptedAnimations` is nil | API namespace |
| `Blizzard_SharedXML/Mainline/Sound.lua` | `C_Sound` is nil | API namespace |
| `Blizzard_SharedXML/Mainline/ModelFrameMixin.lua` | `C_GameRules` is nil | API namespace |
| `Blizzard_HelpPlate/Blizzard_HelpPlate.xml` | `HelpPlateTooltip.LingerAndFade` is nil | `xml.lua` skips `<AnimationGroup>` |

The causes, in the order to fix them:

1. **Constants.** `scripts/api-snapshot.lua` skips the 66 documentation
   tables of `Type = "Constants"`. One of them takes down `TextureUtil.lua`,
   and 4 more files fail after it.
2. **`*Meta` enums.** The client makes `Enum.<Name>Meta` (`MinValue`,
   `MaxValue`, `NumValues`) for each enum. The docs don't list them, but the
   mock can derive them from the snapshot.
3. **Enums and engine functions outside the docs.** `Enum.GameMode`,
   `Enum.StoreError` and `seterrorhandler` need hand-written values.
4. **API namespaces.** `C_CVar`, `C_Timer.NewTicker`, `C_Sound`,
   `C_GameRules`, `C_InputInterfaceStyle` and `C_ScriptedAnimations` need
   stand-ins.
5. **Database colours and GlobalStrings.** `Color.lua` builds the colour
   globals from `C_UIColor.GetColors()`, the GlobalColor table. GlobalStrings
   (`DAYS_ABBR`, `FACTION_HORDE`, `GOLD_AMOUNT`) are not in wow-ui-source at
   all. Both are client data, like the atlas tables: pin them in
   `clientdata/` from wago.tools exports.
6. **XML.** `xml.lua` skips `<Animations>` (see WAP-10). It also skips virtual
   `<Texture>` and `<FontString>` templates (53 and 3 in the two addons), and
   `intrinsic="true"` frames (7). Files with these load, but their regions
   are missing or not styled.

## Proof

The image is on the WAP-14 task, not in the repository. Render it with
`luajit wowproof/cli.lua --config spec/fixtures/blizzard/wut.config.lua`
(it writes `.proof/blizzard/backdrop-template.png`).
The scenario loads `Compat.lua` and `TableUtil.lua` from
`Blizzard_SharedXMLBase`, and `Mainline/NineSliceLayouts.lua`, `NineSlice.lua`
and `Backdrop.xml` from `Blizzard_SharedXML`. It then creates three frames
that inherit `BackdropTemplate`, with `BACKDROP_DIALOG_32_32`,
`BACKDROP_TUTORIAL_16_16` and `BACKDROP_GOLD_DIALOG_32_32`. The pieces, sizes,
texture coordinates and colours all come from Blizzard's Lua, and the art
comes from the pinned Gethe/wow-ui-textures commit.

The render shows one mock gap: 57 recorded `GetNineSlicePiece` calls. The
mock says that a frame with any template has every method that some Blizzard
mixin defines, so `NineSlice.lua`'s `if container.GetNineSlicePiece` probe
gets a recorder instead of nil. It falls back correctly, but with real
templates loaded, the mock must answer from the mixins that the frame
actually has.

## Cost

Measured on i9arch (i9-9880H) with LuaJIT 2.1, 20 processes each,
`Mock.Install` and `Mock.InstallUI` first.

| Load | CPU for the load | Wall time per process | Memory |
| --- | --- | --- | --- |
| nothing (the mock alone) | 0 | 50 to 60 ms | 13.2 MB |
| backdrop files (5 files) | 3 ms | 50 to 60 ms | 14.0 MB |
| SharedXMLBase, SharedXML and dependencies (317 files) | 85 ms | 155 to 160 ms | 19.2 MB |
| the same again after a second `Mock.Install` | 8 ms | | |

The loader compiles each file once per process. A spec file that installs
the mock in each `before_each` pays the 85 ms once, then 8 ms per test. With
`-j`, specs run one process per spec file, so the full load adds about 0.1
seconds per spec file.

| API count (SharedXML and its dependencies) | Value |
| --- | --- |
| Documented API functions that the files call | 183 |
| Of these, missing from the mock | 139 (147 before the stand-ins) |
| Names read while nil (all classes) | 139 |
| Widget methods that the mock records without an implementation | 12 (`SetFont`, `SetDrawLayer`, `SetHorizTile`, `SetVertTile`, `GetTexCoord`, ...) |

`SetDrawLayer`, `SetHorizTile` and `SetVertTile` matter for renders:
NineSlice sets the draw layer and tiling of its pieces through them.

Wider surveys (each with `Blizzard_SharedXML`):

| Addon | Files that load, with SharedXML |
| --- | --- |
| Blizzard_SharedXMLGame | 306 of 327 |
| Blizzard_UIPanelTemplates | 307 of 325 |
| Blizzard_GameTooltip | 301 of 321 |
| Blizzard_Minimap | 318 of 340 |
| Blizzard_UnitFrame | 358 of 390 |
| Blizzard_ActionBar | 325 of 354 |
| Blizzard_FrameXML | 375 of 429 |

## Recommendation

**Load by default** in every mock install, once causes 1 to 4 are fixed:
`Blizzard_SharedXMLBase` and `Blizzard_SharedXML` with their dependencies
(`Blizzard_Menu`, `Blizzard_Colors`, `Blizzard_Fonts_Shared`,
`Blizzard_Narration`, `Blizzard_HelpPlate`, `Blizzard_ProjectConstants`,
`Blizzard_PrintHandler`, `Blizzard_LoadLocale`). These give `Mixin`, pools,
`CallbackRegistry`, `BackdropTemplate`, `NineSlice`, `PixelUtil`, layout
frames, scroll boxes, button and panel templates and `SharedTooltipTemplates`.
They cost about 0.1 seconds per process. Then remove the hand-written copies:
the mock's `Methods:SetBackdrop` family and `BackdropTemplateMixin`, the
`ScrollUtil`, `CreateDataProvider` and `ColorMixin` stand-ins in
`wowmock/init.lua`, and `TooltipBackdropTemplate` in `wowmock/templates.lua`.
Until then, the file list mode (`Blizzard.Load(name, { files = ... })`) gives
a spec the real template without the rest.

**Load on request** (a spec or a proof asks for them by name):
`Blizzard_SharedXMLGame`, `Blizzard_UIPanelTemplates`, `Blizzard_GameTooltip`
and `Blizzard_Minimap`. Addons skin and reparent these, and a test of that
needs the real frames. They load to about 94 percent today, but
`GameTooltip` and `Minimap` are filled by the engine (tooltip lines, minimap
texture). The mock must give data for them first.

**Never**: the default UI itself, such as `Blizzard_FrameXML`, `Blizzard_UIParent`,
`Blizzard_ActionBar`, `Blizzard_UnitFrame` and `Blizzard_CompactRaidFrames`.
They need most of the engine (secure state, units, bindings, CVars) and
replace what our addons draw. Also never: the glue screens (`AllowLoad: Glue`),
the store, character creation, and `Blizzard_APIDocumentation*`.

## Follow-up work

- WAP-28: fix causes 1 to 4 so SharedXMLBase and SharedXML load fully, then
  load them by default.
- WAP-29: pin GlobalStrings and the GlobalColor table in `clientdata/` from
  wago.tools exports.
- WAP-30: answer method probes from a frame's real mixins
  (`wowmock/init.lua`, after WAP-10).
- WAP-31: virtual `<Texture>` and `<FontString>` templates and intrinsic
  frames in `wowmock/xml.lua`.
