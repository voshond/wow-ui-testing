# wow-ui-testing

Shared test and UI-proof tooling for World of Warcraft addons. Addon repos pin
one commit of this library and fetch it into a gitignored `.wut/` folder, so
every addon tests against the same runner, the same mocked client and the same
Blizzard client data.

## Packages

| Package | What it is |
| --- | --- |
| `wowproof/` | Renders the frame tree of a mocked client to PNG and an HTML contact sheet. Talks to widgets only through adapters. See [wowproof/README.md](wowproof/README.md). |
| `wowtest/` | A busted-style spec runner for LuaJIT and Lua 5.1 (describe / it / before_each / after_each, path, name and tag filters, parallel runs), configured per addon by a `wut.config.lua`. |
| `wowmock/` | A mocked WoW client that loads an addon through its TOC, fires events and timers, and is held to a generated snapshot of Blizzard's documented client API. |

`clientdata/` pins the Blizzard client build the mock and the proof art follow
(Gethe/wow-ui-source, Gethe/wow-ui-textures, wago.tools exports), so a client
build bump happens once for every addon.

## Requirements

- LuaJIT (the BLP decoder, the quad painter and the text measurer in `wowproof` use its ffi); Lua 5.1 runs everything else
- FreeType (`libfreetype.so.6`) for `wowproof`'s text
- ImageMagick for `.tga`/`.blp` textures, atlas crops and the PNG write. It already pulls in FreeType

Without LuaJIT or FreeType, `Proof.New` stops with an error that names what is
missing.

## Running the specs

```sh
luajit wowtest/cli.lua -j               all specs, one process per CPU
luajit wowtest/cli.lua runner/          only spec/runner/
luajit wowtest/cli.lua -t "full health" only tests whose name contains the text
luajit wowtest/cli.lua --tag shields    only tests tagged #shields
luajit wowtest/cli.lua --times          also time each spec file (and its peak memory with -j)
luajit wowtest/cli.lua --lint           check the addon's globals (Linting globals)
```

A `--times` run saves each spec file's seconds to `.wowtest-times.lua` next
to the config (add it to `.gitignore`). Later `-j` runs start files without a
timing first (largest first), then the timed ones, slowest first, so the run
does not end on one long file.

A run that selects no tests fails. With `-j`, a spec file whose worker died
before it reported a result fails too, and so does each file the run did not
start after that. The FAIL line names the signal. Signal 9 is usually a memory
cap or the OOM killer. Under LuaJIT the parent ignores SIGTERM while its
workers run, so a memory-capped `systemd-run --scope` that stops every process
still gets the summary and a non-zero exit. Lua 5.1 works as well as LuaJIT, except for
specs that load the BLP decoder, the quad painter or the text measurer.

Each `-j` worker needs as much memory as its spec file's largest client:
about 50 MB for a small addon, and 0.5 to 0.9 GB for a spec that builds a
raid of unit frames. `--times` with `-j` prints each file's peak in MB. On a
16 GB machine, run one suite at a time in a capped scope with `-j 4`:

```sh
systemd-run --user --scope --quiet -p MemoryMax=6G -p MemorySwapMax=0 luajit wowtest/cli.lua -j 4
```

The largest consumer suite measured (1241 specs, one spec file at 3.7 GB)
peaks at 3.7 GB in total that way. Without the cap, `-j` starts one worker per
CPU and can run the machine out of memory.

### Workers on another machine

`--remote HOST[:N]` adds N workers on another machine over ssh, next to the
local `-j` workers. Without N, the host gets one worker per CPU. Use
`WOWTEST_REMOTE` instead of the option when a wrapper script starts the run:

```sh
luajit wowtest/cli.lua -j 4 --remote arch:16
WOWTEST_REMOTE=arch:16 luajit tests/run.lua -j 4
```

The run copies the project with rsync to
`~/.cache/wowtest-remote/<name>-<hash>/` on the host. It also copies the
library when it is outside the project (`WUT_DIR`). The copy leaves out
`.git`, `.proof`, `.proof-art` and the Blizzard source, and the host keeps its
own copy of that source. Workers on the host and on this machine claim spec
files from one queue. The host takes the slowest files first and this machine
takes the fastest first.

Each run cleans the host before it copies. It deletes copies that no run used
for a day. It keeps the 6 newest copies and deletes older ones that no run
used for an hour. One copy of an addon is about 250 MB, so the host keeps
about 1.5 GB at most.

A run logs in to the host once for each 8 worker slots, so 20 slots open 3
logins. It opens them one after the other, and every worker and rsync runs
over them as an ssh session (ControlMaster). sshd's defaults allow this:
`MaxStartups` (10) limits logins in progress at the same time, and
`MaxSessions` (10) limits sessions on one login.

The host needs ssh key login without a prompt, rsync and luajit. Remote
workers run under `nice`. When the host has `systemd-run`, the workers of all
runs share `wowtest.slice`, capped at `WOWTEST_REMOTE_MEMORY` (default `12G`).
A worker that goes over the cap is killed, and another worker runs its file
again. When the host does not answer,
the run prints a WARNING and runs every file here. When a remote worker fails
without a result, a second worker runs its file again, and that worker slot stops.

## Configuring wowtest

`wowtest/cli.lua` reads `wut.config.lua` (or `tests/wut.config.lua`, or the
file given with `--config`) from the directory it runs in:

```lua
return {
	specs = {
		{ dir = "tests/spec/" },
		{ dir = "MyLib/spec/", prefix = "mylib/" },
	},
	pattern = "*_spec.lua",
	path = { "./tests/?.lua" },
	setup = "tests/setup.lua",
	syntax = { include = { "MyAddon" }, exclude = { "*/Libs/*" } },
}
```

- `specs`: spec dirs; a `prefix` names the dir's files in output and filters.
- `pattern`: spec file name pattern.
- `path`: entries prepended to `package.path`. The library root is always on
  it, so specs can `require("wowproof")` from a fetched copy.
- `setup`: a file run once per process before any spec file.
- `syntax`: Lua files loaded (not run) on every run, to catch syntax errors in
  code no spec touches.
- `proof`: what the render CLI reads, see
  [Rendering for agents](#rendering-for-agents).
- `driver`: what the driver CLI reads, see
  [Driving an addon](#driving-an-addon).
- `lint`: what `--lint` checks, see [Linting globals](#linting-globals).

### Linting globals

`luajit .wut/wowtest/cli.lua --lint` checks every global the addon's Lua files
read or write, from LuaJIT's compiled bytecode, and fails on a problem:

```lua
lint = {
	include = { "MyAddon" },
	exclude = { "*/Libs/*" },
	globals = { "SLASH_MYADDON*", "BINDING_NAME_MYADDON_*" },
	allow = { "LibStub" },
	clientdata = { "tests/globals.lua" },
},
```

```console
$ luajit .wut/wowtest/cli.lua --lint
MyAddon/Core.lua:41: writes the global count
MyAddon/UI.lua:12: reads the unknown global GameTooltp
Lint: 9 files, 2 problems
```

A write is a problem unless the name is the addon's own: a SavedVariable or
`AddonCompartmentFunc` function of a TOC in `include`, or a `globals` entry. A
read is a problem unless the client has the name (the API snapshot, Lua's base
library, a frame Blizzard's XML names, or a global `wowmock` defines), the
addon writes it, or `allow` lists it. Entries are names, or patterns where `*`
matches any text. `clientdata` adds the host's GlobalStrings tables
(`scripts/global_tables.py --scan`). Writes through `_G` are not seen.

## Using wowmock

```lua
local Mock = require("wowmock")
local Loader = require("wowmock.loader")

Mock.Extend("MyAddon", {
	globals = { "MyAddon", "MyAddonDB" },
	install = function(mock) _G.LibStub = MyLibStubStandIn end,
	installUI = function(mock) end,
})
Mock.Install()
Mock.InstallUI()
Loader.Skip({ "Libs/SomeLib/" })
local ns = Loader.LoadToc("MyAddon/MyAddon.toc", "MyAddon")
Mock.FireEvent("ADDON_LOADED", "MyAddon")
Mock.RunTimers()
Mock.Advance(2.5)
```

- `Mock.Install()` resets the client; `Mock.InstallUI()` adds client UI and a
  unit API that returns secrets (see [Game state](#game-state)). Extensions are kept by name: their `globals`
  are cleared on every install and their steps run before the API is enforced.
  An install also removes the previous install's named widgets from `_G`, so
  the garbage collector can free the previous client. A widget the spec still
  holds in a local keeps its client alive until the spec drops it.
- Every install loads Blizzard's own `Blizzard_SharedXMLBase`,
  `Blizzard_SharedXML`, `Blizzard_GamepadSmartNavigation` and
  `Blizzard_StaticPopup` and their dependencies from the pinned wow-ui-source
  (`wowmock/blizzard.lua`): `Mixin`, pools, `CallbackRegistry`,
  `BackdropTemplate`, `NineSlice`, `ColorMixin`, layout frames, scroll boxes,
  menus, static popups, and the button, panel and tooltip templates are the
  client's code. The popup frames (`StaticPopup1` to `4`) load at the first
  `StaticPopup_Show`.
  The first install checks out the pinned commit into the library's
  `.client-source/forever` (needs `git` and network once); `WUT_CLIENT_SOURCE`
  names another checkout of that commit instead. It adds about 0.1 seconds
  per test process. Every client enum, its `Enum.<Name>Meta` and the
  documented `Constants` tables come from the snapshot. `print` reaches
  `Mock.messages` through Blizzard's print handler.
- Menus and static popups are Blizzard's, answered with clicks
  (`wowmock/dialogs.lua`). `Mock.PickMenu(text, ...)` clicks the entry `text`
  of the open menu (more texts click through submenus:
  `Mock.PickMenu("Sort", "By name")`). `Mock.AcceptPopup(text)` types `text`
  into the shown popup's edit box (when given) and clicks its first button;
  `Mock.CancelPopup()` clicks its second. Each names what is shown when its
  entry or popup is not there.
- Every widget method and documented global is checked against the snapshot
  in `wowmock/snapshots/` (`Mock.API`): undocumented methods, missing
  arguments and refused secrets raise errors. Protected calls in combat are
  dropped (see below).
  `Mock.API.UseSnapshot(path)` switches builds. Frame types without their
  own mock behaviour (`QuestPOIFrame`, `ItemButton`) are still held to their
  documented methods, and their calls are recorded in `__calls`. GameTooltip's engine methods
  that the client's documentation leaves out (`SetOwner`, `AddLine`,
  `NumLines`, ...) are listed in `Mock.API.UNDOCUMENTED`.
- A `GameTooltip` keeps its owner and lines (`wowmock/tooltip.lua`):
  `SetOwner` places it by its anchor type and clears it, each line shows on
  its `TextLeftN` and `TextRightN` font strings, the tooltip sizes itself to
  them, and `Hide` drops the owner. Lines do not wrap.
- `Mock.RunTimers()` runs every pending `C_Timer` callback at once
  (`After`, `NewTimer`, and one tick of each `NewTicker`). Timers Blizzard's
  own code starts while the mock loads it (`SmoothStatusBar.lua`'s ticker) wait
  in `Mock.blizzardTimers` instead, which only `Mock.Advance` runs.
  `Mock.Advance(seconds[, step])` moves `GetTime()` forward in steps of 0.1
  seconds and runs the timers that came due, the `OnUpdate` scripts of
  visible frames and the animation groups of visible regions on each step.
  Each step counts a frame in `Mock.frame`. `Mock.OnStep(fn)` runs
  `fn(elapsed, frame)` at the end of every step, to check invariants on each
  frame; it returns a function that removes the hook.
- `GetPhysicalScreenSize()` returns `Mock.SCREEN` (a 1920x1080 display), so
  `PixelUtil.GetPixelToUIUnitFactor()` is 768 / 1080. `debugstack(thread?,
  start?, count1?, count2?)` returns the stack like the client: start 1 is
  its caller, the first count1 (12) and last count2 (10) lines with `...`
  between. Files `Loader.LoadToc` loaded show as
  `Interface/AddOns/<addon>/<path>`, so an addon finds its folder with
  `debugstack(1, 1, 0):match("AddOns[\\/](.-)[\\/]")`. Stand-in: the line
  format is Lua's traceback (`path:line: in function 'name'`).
- `SetAttribute` runs `OnAttributeChanged` on every set, also of the same
  value (Blizzard's panel manager relies on it), and `SetAttributeNoHandler`
  sets without it. An empty edit box's `GetText()` is `""`.
- A button's `SetNormalAtlas`, `SetPushedAtlas`, `SetHighlightAtlas` and
  `SetDisabledAtlas` fill the slot's texture with the atlas, as the
  `Set*Texture` calls do with a file. A blend mode given to
  `SetHighlightTexture` or `SetHighlightAtlas` stays on the texture.
- `GetDebugName()` never returns nil: a region's global name, else its
  parent's debug name and the key that holds it (`Minimap.ZoomIn`), else its
  parent's and a hex number. Stand-in: the client puts the region's address
  there; the mock puts its creation index, the same each run.
- Errors raise by default, so a spec fails at the first one. With
  `Mock.collectErrors = true` an error in a script, a timer or an `OnEvent`
  goes to `Mock.errors` with its traceback and to the handler the addon set
  with `seterrorhandler`, and the mock carries on, like the client.
  `geterrorhandler()` then returns `Mock.ReportError`, which does the same.
  A handler that chains to the handler it found before (`error`, or
  `Mock.ReportError`) handles and records each error once, and an error
  inside the handler is dropped.
- Combat protection works like the client's. A frame from a `Secure`
  template is protected explicitly, and every frame that holds one is
  protected too: `IsProtected()` returns `true, true` and `true, false`.
  Anchors do not spread protection in the mock. In combat, a documented
  protected method that addon code calls on a protected frame does nothing.
  The call goes to `Mock.blockedCalls` as `{ addon, call, stack }`, and
  `ADDON_ACTION_BLOCKED` fires with the addon and the call
  (`"MyButton:SetPoint()"`). The addon is the innermost addon file on the Lua
  stack, else the addon loaded last. Code in `Mock.RunUntainted` is not
  blocked. Dropping is the default because the client drops the call and the
  addon carries on, so a spec sees the state a player sees. Set
  `Mock.raiseBlockedCalls = true` to raise an error instead, which stops a
  spec at the first blocked call. `Mock.Install` resets both.
- Blizzard's code is secure, as in the client: its files load in
  `Mock.RunUntainted`, and a handler that secure code sets (`SetScript`,
  `HookScript`, Blizzard's XML scripts, `C_Timer` callbacks) runs untainted
  whoever triggers it. An addon's `hooksecurefunc` hook runs tainted, even
  when Blizzard's code calls the hooked function. `issecurevalue` is a
  stand-in: the mock taints code, not values, so it answers `issecure()`.
  `C_RestrictedActions.IsAddOnRestrictionActive` is true for the combat
  restriction in combat lockdown.
- `Mock.CountCalls()` counts widget method calls from zero and returns
  `{ total, methods = { [name] = n }, widgets = { [widget] = n } }`.
  `Mock.CountedClock(msPerCall)` (default 0.003 ms) adds that cost to
  `debugprofilestop` for each widget call, so a perf budget reads the same on
  every machine. `Mock.Install` resets the frame count, hooks, errors and
  counters.
- Animation groups play on that clock (`wowmock/animation.lua`): orders,
  start and end delays, smoothing, `REPEAT` and `BOUNCE`, reverse play,
  `Pause`, `Finish` and `SetToFinalAlpha`, with `OnPlay`, `OnUpdate`,
  `OnLoop`, `OnPause`, `OnStop` and `OnFinished` on time. Alpha, Translation,
  Scale, Rotation and FlipBook change what the proof draws
  (`Mock.AnimationState(region)`). Rotation turns a texture's or line's own
  quad counterclockwise around its origin. Like the
  client, `GetRect` and anchors ignore animations, and children move and
  scale with their parent.
- Geometry comes from the anchors, like the client's. `GetWidth`,
  `GetHeight` and `GetSize` return the size the anchors give on an axis they
  span (two anchors on different sides of it, or `SetAllPoints`), else the
  stored size. `UIParent` and `WorldFrame` have the screen's size
  (`Mock.SCREEN`, 1920x1080). The rects (`GetRect`, `GetLeft`, ...) share
  one layout until a widget setter, a new object or a frame step changes it.
- `OnSizeChanged` fires at once for `SetSize` and its kin, except inside an
  `OnLoad`. Each frame step ends with a layout pass (`Mock.LayoutPass`): a
  shown frame whose anchored size changed, or whose size an `OnLoad` set,
  gets `OnSizeChanged` then, as the client's layout does. Anchoring alone,
  as in an XML load, fires nothing until that pass.
- Widgets keep their state in `obj.__state` and record unimplemented calls in
  `obj.__calls`; `wowproof.adapters.mock_state` renders them. Setters the
  mock implemented after v0.1.8 (`EnableMouse`, `SetMultiLine`,
  `SetTextInsets`, `SetWordWrap`, `SetShadowOffset`, `SetHorizTile`, ...)
  keep state and still record their calls. Specs should read the getter
  (`IsMouseEnabled`, `GetTextInsets`) where one exists. A widget keeps its
  calls in a compact log (`obj.__log`) until a spec reads `obj.__calls`. The
  first read turns the log into the list of `{ method, args... }`, and later
  calls append to that list.
- `Mock.SetHovered(frame[, hovered])` puts the mouse over a frame (or takes it
  away) and runs `OnEnter` or `OnLeave`. `IsMouseOver` reads it, and the proof
  draws the frame's `HIGHLIGHT` layer only while it is hovered or a button
  locked its highlight (`LockHighlight`), as in the client.
- Input drivers (`wowmock/input.lua`) act like a player. `Mock.MoveCursor(x, y)`
  moves the cursor (screen units from the bottom left, off screen until moved)
  and runs `OnLeave` and `OnEnter` when the frame under it changes.
  `Mock.Click(frame[, button, x, y])`, `Mock.Drag(frame, dx, dy[, button])`
  and `Mock.Wheel(frame, delta)` aim at the frame's centre (or a point in it)
  and act on the frame on top there, which they return: shown, taking that
  input, inside its hit rect insets, by strata, then level. `GetMouseFoci`
  and `IsMouseButtonDown` answer from the same state. Clicks respect
  `IsEnabled` and `RegisterForClicks` and flip a check button before
  `OnClick`; drags move frames that `StartMoving`. `Mock.Slash("/cmd args")`
  runs a `SlashCmdList` handler, and `Mock.Press(key)` runs the key's binding
  (`SetBinding`, an addon's `Bindings.xml`, `CLICK <button>:<mouse button>`);
  Escape closes the shown `UISpecialFrames`. `SetOverrideBinding`,
  `SetOverrideBindingClick` and `ClearOverrideBindings` keep overrides per
  owner (`Mock.overrideBindings`); they win over the key's binding, a
  priority one over the others, else the latest.
- `GetEffectiveScale` multiplies the scales up the parent chain and stops at
  a region with `SetIgnoreParentScale(true)`. `SetAtlas(name, true)` takes
  the size and tiling of the atlas `C_Texture.GetAtlasInfo` gives. It
  answers from the pinned atlas table (see Client data), case-insensitively;
  `Mock.atlasInfo[name] = { width, height, tilesH, tilesV }` overrides an atlas.
- Font strings measure their text with `wowproof.text`, the measurer the
  proof draws with (text that fits its width at the UI scale also fits when
  drawn at the device scale, so `SetWidth(GetUnboundedStringWidth())` never
  cuts it): `GetStringWidth`, `GetUnboundedStringWidth`,
  `GetWrappedWidth`, `GetStringHeight`, `GetNumLines` and `IsTruncated` come
  from the real font file, wrapped at the set width, `SetWordWrap`,
  `SetNonSpaceWrap`, `SetMaxLines` and `SetSpacing`. `SetShadowOffset` and
  `SetShadowColor` (and their getters) fall back to the font object's. A
  font string or font object without its own font takes the font of the
  object it inherits (`SetFontObject`, XML `inherits`, up the chain), and an
  XML `<FontFamily>` is a font object with its roman member's font. The
  `GameFont` set has the client's 1, -1 black shadow. `Fonts\` paths resolve
  to the client's own files through `wowproof.sources.game_fonts`, fetched
  once into `.proof-art/fonts-<build>/` (`WOWPROOF_FONTS_FETCH=0` keeps it to
  the cache). `Mock.fontFile = function(path) return "MyAddon/Fonts/Own.ttf" end`
  resolves other fonts. Widths are in device pixels, like the client's:
  `Mock.textScale` (default 1) times the effective scale gives the pixels per
  UI unit. Without LuaJIT or a font file, widths fall back to an estimate and
  the mock warns once per font.
- `wowmock/api.lua` is plain Lua 5.1 without ffi, so other Lua hosts can
  `dofile` it and check their own mocks against the same snapshot.

### Aura buttons

Blizzard's aura buttons (the `AuraButton` intrinsic and
`CustomAuraButtonTemplate` with `AuraButtonSharedMixin` and
`CustomAuraButtonSharedMixin`) are not loaded by default. A host that builds
aura buttons loads their files from the pinned source after `Mock.Install()`:

```lua
local Blizzard = require("wowmock.blizzard")

Blizzard.Load("Blizzard_PrivateAurasUI", { files = { "Shared/PrivateAurasTooltip.lua" } })
Blizzard.Load("Blizzard_SharedXMLGame", { files = { "Tooltip/TooltipDataHandler.lua" } })
Blizzard.Load("Blizzard_GameTooltip", { files = { "GameTooltip.lua" } })
Blizzard.Load("Blizzard_AuraContainer", { files = {
	"Blizzard_AuraContainerShared.lua", "Blizzard_AuraContainerUtil.lua",
	"Blizzard_AuraButton.lua", "Blizzard_AuraButton.xml", "Blizzard_AuraButtonTooltip.xml",
	"Blizzard_CustomAuraButton.lua", "Blizzard_CustomAuraButton.xml",
} })
```

- `CreateFrame("AuraButton", nil, parent, "CustomAuraButtonTemplate")` then
  runs Blizzard's code for `SetIcon`, `SetDurationCooldown`,
  `SetTooltipAnchorPoint` and the rest of the mixins. The methods an addon
  may call run untainted, like the client's secure delegates.
- `button:SetAuraInstance(unit, auraData)` assigns an aura (`auraType =
  AuraContainerAuraDataType.Aura`, `icon`, `duration`, `expirationTime`): the
  icon texture gets the aura's icon, the cooldown its duration, and the proof
  draws both. Without an aura the button hides, as in the client.
- A native aura container (`CustomAuraContainerTemplate`) makes its buttons
  from the template once it is loaded. Then `SetUnit`, `UpdateAllAuras`,
  `UNIT_AURA` and the group setters give each enabled group's buttons the
  unit's auras from `Mock.State`, in order, filtered by the group's filter
  string and up to its `maxFrameCount`. The other buttons hide. Blizzard's
  flow layout (`AnchorUtil.FlowLayoutMixin`) places the shown buttons by the
  group layouts and sizes the container to them; slots stay where their host
  anchors them. The container ignores sort methods and candidate filters,
  and its stand-ins for the dispel, count and duration text methods stay on
  top of Blizzard's. The fixture scenario `auras` draws such a container:
  `luajit wowproof/cli.lua --config spec/fixtures/proof/wut.config.lua auras --at 3`.
- `Mock.SetHovered(button)` on a button with an aura shows Blizzard's
  `AuraButtonTooltip` (`GameTooltipDataMixin`), owned by the button and at its
  tooltip anchor. Its lines come from the mock's `C_TooltipInfo`: the aura's
  name in white, then its description (`description` on the aura, else
  `Mock.spells[spellId].description`). The client's time-left line and other
  spell lines are not modelled. An aura the unit does not have in `Mock.State`
  keeps the tooltip hidden.
- The mock opens no pandemic windows
  (`C_UnitAuras.GetRefreshCarryOverDuration` returns nil).

### Game state

`wowmock/state.lua` (`Mock.State`) sets units, health, power, absorbs, auras,
casts, combat, target, focus, pet, boss units and the group. Each setter
stores the state and fires the events the client fires, so the addon updates
itself from its own event handlers. The client's unit and aura functions
(`UnitHealth`, `UnitCastingInfo`, `C_UnitAuras.GetAuraDataByIndex`, ...) read
the same state.

```lua
local State = require("wowmock.state")

Mock.Install()
Loader.LoadToc("MyAddon/MyAddon.toc", "MyAddon")
State.Preset("party")                 -- party of five in combat, a boss as target
Mock.FireEvent("PLAYER_LOGIN")

State.SetHealth("party2", 1200, 4000) -- UNIT_MAXHEALTH, UNIT_HEALTH
local renew = State.AddAura("party2", { name = "Renew", spellId = 139, duration = 15 })
State.StartCast("target", { name = "Fireball", spellId = 133, duration = 3 })
State.StopCast("target", "interrupted")
State.SetCombat(false)                -- PLAYER_REGEN_ENABLED after lockdown ends
```

| Setter | Events |
| --- | --- |
| `SetHealth(unit, cur, max?)` | `UNIT_MAXHEALTH`, `UNIT_HEALTH` |
| `SetPower(unit, cur, max?, powerType?)` | `UNIT_DISPLAYPOWER`, `UNIT_MAXPOWER`, `UNIT_POWER_UPDATE` |
| `SetAbsorbs(unit, { absorb, healAbsorb, incomingHeals })` | `UNIT_ABSORB_AMOUNT_CHANGED`, `UNIT_HEAL_ABSORB_AMOUNT_CHANGED`, `UNIT_HEAL_PREDICTION` |
| `SetUnit(unit, fields)` | `UNIT_NAME_UPDATE`, `UNIT_LEVEL`, `UNIT_CONNECTION`, `UNIT_FLAGS`, `UNIT_FACTION`, `PLAYER_ROLES_ASSIGNED`, and the ones above |
| `AddAura`, `UpdateAura`, `RemoveAura`, `ClearAuras` | `UNIT_AURA` with the client's update info |
| `StartCast(unit, { channel = true? })`, `StopCast(unit, result?)` | `UNIT_SPELLCAST_START`, `_STOP`, `_SUCCEEDED`, `_INTERRUPTED`, `_FAILED`, `_CHANNEL_START`, `_CHANNEL_STOP` |
| `SetCombat(bool)` | `PLAYER_REGEN_DISABLED`, `PLAYER_REGEN_ENABLED`, `UNIT_FLAGS` |
| `SetTarget`, `SetFocus`, `SetPet`, `SetBoss(i)`, `SetArena(i)`, `SetNpc`, `RemoveUnit` | `PLAYER_TARGET_CHANGED` and `UNIT_TARGET`, `PLAYER_FOCUS_CHANGED`, `UNIT_PET`, `INSTANCE_ENCOUNTER_ENGAGE_UNIT`, `ARENA_OPPONENT_UPDATE` |
| `SetGroup({ raid = bool?, leader = token?, members = { ... } })` | `GROUP_ROSTER_UPDATE`, `PARTY_LEADER_CHANGED` for a new leader |
| `SetGroupLeader(unit)` | `PARTY_LEADER_CHANGED`, `GROUP_ROSTER_UPDATE` |
| `RequestInvite(name, payload?)` | the `PARTY_INVITE` popup, then `PARTY_INVITE_REQUEST` |
| `CancelInvite()` | the popup hides, `PARTY_INVITE_CANCEL` |

- Setters take any unit token (`party3`, `raid17`, `boss2`, `partypet1`).
  `SetTarget("party2")` puts the same unit behind both tokens, so a change
  to it fires its events for each of them. In a raid the player is `raid1`.
- `State.Preset("solo" | "party" | "raid")` starts from `State.Clear()` and
  builds the scenario through the setters: the player alone, a party of five
  in combat against `boss1` as target, or a raid of twenty.
- Until a scenario sets units, every token answers with a sample unit.
  `State.Clear()` (and each preset) drops it, so only set units exist.
- After `Mock.InstallUI()` the readers return secrets wherever the snapshot
  says the restricted client does. Aura fields other than `auraInstanceID`
  are secret while `Mock.aurasSecret` is true.
- `State.Get(unit)` returns the stored unit for checks in specs.
- The group's leader is the player unless `leader` names a member's token.
  `UnitIsGroupLeader` reads it, and `GetRaidRosterInfo` gives the leader
  rank 2.
- `C_PartyInfo.InviteUnit(name)` only records the name. `RequestInvite`
  shows Blizzard's `PARTY_INVITE` popup with `INVITATION` before the event,
  as the client's handler does, so an addon can hide it. `AcceptGroup` and
  `DeclineGroup` (or the popup's buttons) answer it and fire nothing: join
  the group with `SetGroup`. `State.GetInvites()` returns
  `{ sent = { name, ... }, incoming = { name, answer } }` for checks.
- A unit's `surname` field is Forever's second name part: `UnitName`
  returns `name, surname` as Forever's client does (Blizzard's Camelot
  NameUtil reads it so). A unit without one returns `name, realm`.
- `MAX_PARTY_MEMBERS`, `NUM_BAG_SLOTS`, `NUM_REAGENTBAG_SLOTS`,
  `NUM_TOTAL_EQUIPPED_BAG_SLOTS` and `BACKPACK_CONTAINER` have the client's
  values. The bag counts come from `Enum.BagIndex`, because the API docs
  leave them out.

### World and map state

`wowmock/world.lua` adds the player's place in the world to `Mock.State`.
Positions are world coordinates as `UnitPosition` returns them: an instance
(the client's MapID, 0 for the Eastern Kingdoms), `y` (north) and `x` (west)
in yards. Facing is `GetPlayerFacing`'s: radians counter-clockwise from north.

```lua
State.SetPosition(0, -9464, 62)  -- Goldshire: ZONE_CHANGED_NEW_AREA, best map Elwynn Forest (1429)
State.SetFacing(math.pi / 2)     -- west
State.SetSpeed(7)                -- PLAYER_STARTED_MOVING; each Mock.Advance step moves the player
Mock.Advance(2)
local position = C_Map.GetPlayerMapPosition(1429, "player")
```

| Setter | Events |
| --- | --- |
| `SetPosition(instance, y, x)` | `PLAYER_ENTERING_WORLD` on another instance, `ZONE_CHANGED_NEW_AREA` on another best map |
| `SetFacing(radians)` | none, as in the client |
| `SetSpeed(yardsPerSecond)` | `PLAYER_STARTED_MOVING`, `PLAYER_STOPPED_MOVING`; crossing onto another map fires `ZONE_CHANGED_NEW_AREA` |
| `SetIndoors(bool)` | `ZONE_CHANGED_INDOORS`, `MINIMAP_UPDATE_ZOOM` |
| `SetZone(zone, subzone?)` | `ZONE_CHANGED_NEW_AREA` on a new zone, `ZONE_CHANGED` on a new subzone |
| `SetTaxiNodes(uiMapID, nodes)` | `TAXI_NODE_STATUS_CHANGED` |
| `SetGraveyards(uiMapID, graveyards)` | `REQUEST_CEMETERY_LIST_RESPONSE` |
| `SetAreaPOIs(uiMapID, pois)` | `AREA_POIS_UPDATED` |
| `SetVignettes(vignettes)` | `VIGNETTES_UPDATED` |
| `SetExploration(uiMapID, { areaIDs, textures })` | `MAP_EXPLORATION_UPDATED` |
| `SetQuestLines(uiMapID, questLines)` | `QUESTLINE_UPDATE` |
| `SetDungeonEntrances(uiMapID, entrances)` | none |
| `SetMapLevels(uiMapID, playerMin, playerMax, petMin?, petMax?)` | none |
| `SetMovement({ flying, swimming, falling, taxi, runSpeed, flightSpeed, swimSpeed })` | `PLAYER_CONTROL_LOST` when a taxi flight starts, `PLAYER_CONTROL_GAINED` when it ends; nothing else |
| `SetGameTime(hour, minute)` | none |
| `SetProfessions({ { name, icon, rank, maxRank, skillLine, rankModifier, kind }, ... })` | `SKILL_LINES_CHANGED` |
| `SetAchievementCriteria(achievementID, { criteria, ... })` | `CRITERIA_UPDATE` |

- Other units have a position when a `State.SetGroup` member or
  `State.SetUnit` gives `y`, `x` and `instance` (the player's by default),
  or `State.SetUnitPosition(unit, instance, y, x)` sets one. `UnitPosition`
  and `C_Map.GetPlayerMapPosition` answer for them; nothing fires, as the
  client sends no event when a unit moves.
- `UnitPosition`, `GetPlayerFacing`, `IsPlayerMoving`,
  `IsIndoors`, `GetInstanceInfo`, the zone texts and `C_Map` (`GetMapInfo`,
  `GetMapChildrenInfo`, `GetMapRectOnMap`, `GetBestMapForUnit`,
  `GetPlayerMapPosition`, `GetWorldPosFromMapPos`, `GetMapPosFromWorldPos`,
  `GetMapInfoAtPosition`, `GetAreaInfo`, `GetMapLevels`) answer from that
  state and the pinned map table (Client data).
- `GetUnitSpeed("player")` returns the `SetSpeed` speed and the base speeds
  (7, 7 and 4.72 yards per second by default), secret under unit
  restrictions. Other units stand still at the base speeds. `IsFlying`,
  `IsFalling`, `IsSwimming` and `UnitOnTaxi` read `SetMovement` for the
  player and are false for other units.
- The user waypoint: `C_Map.SetUserWaypoint(point)` keeps a copy and fires
  `USER_WAYPOINT_UPDATED`, unless `CanSetUserWaypointOnMap` refuses the map
  (the cosmic and world maps). `GetUserWaypoint`, `HasUserWaypoint` and
  `GetUserWaypointPositionForMap` read it. `ClearUserWaypoint` stops a
  super-tracked waypoint (`SUPER_TRACKING_CHANGED`), then fires
  `USER_WAYPOINT_UPDATED`. `UiMapPoint` is Blizzard_ObjectAPI's own.
- `GetGameTime` reads the clock `SetGameTime` set, running on with
  `Mock.Advance`, else the server clock (UTC). `C_DateAndTime.IsDayTime` is
  true from 06:00 to 18:00 game time.
- `GetProfessions` returns the list indices of the first two primary
  professions, then archaeology, fishing and cooking (`kind`).
  `GetProfessionInfo(index)` returns the record's name, icon, rank, maxRank,
  numSpells, spellOffset, skillLine, rankModifier, the specialization values
  and the name again.
- `GetAchievementNumCriteria` and `GetAchievementCriteriaInfo` read the
  `SetAchievementCriteria` records (`criteriaString`, `completed`,
  `quantity`, `reqQuantity`, `criteriaID`, ...).
- `C_EncounterJournal.GetDungeonEntrancesForMap` reads `SetDungeonEntrances`.
  `GetNumSubgroupMembers` counts the other members of the party, or of the
  player's raid subgroup.
- Stand-ins: the pinned map table has no level ranges, so `GetMapLevels`
  answers 0s for a map without `SetMapLevels`. The client's day and night
  hours are not verified.
- The best map is the smallest zone map whose world rect holds the position,
  else its continent. The client decides by area, so where two zone rects
  overlap, the mock can pick the other zone.
- Moving onto another map sets the zone text to that map's area name and
  clears the subzone. `SetZone` sets the texts until the next map change.
- The map data lists start empty. Records are the client's structures, with
  `position = { x, y }` on their map; a vignette also gives its `uiMapID`.
- `Mock.Install` puts the player outdoors and standing in Stormwind City.
  `State.GetWorld()` returns the stored position for checks in specs.

### Quest log

`wowmock/quests.lua` adds the player's quest log to `Mock.State`. A quest
record has a `questID` and a `title`, and any of `level`, `difficultyLevel`,
`suggestedGroup`, `frequency`, `header`, `isComplete`, `isFailed`, `isHidden`,
`classification`, `tag` (QuestTagInfo), `isTrivial`, `pushable`,
`canAbandon`, `watched`, `objectives` (QuestObjectiveInfo records), `uiMapID`
with `x` and `y`, `description`, `objectivesText`, `completionText`,
`rewards` and `choices` (`{ name, texture, count, quality, isUsable, itemID }`),
`money` and `xp`.

```lua
State.SetQuests({
	{ questID = 60, title = "Kobold Candles", level = 7, header = "Elwynn Forest", uiMapID = 1429, x = 0.35, y = 0.55,
		objectives = { { text = "Large Candle: 3/8", type = "item", numFulfilled = 3, numRequired = 8 } } },
})                                           -- QUEST_ACCEPTED(60), QUEST_LOG_UPDATE
State.UpdateQuest(60, { isComplete = true }) -- UNIT_QUEST_LOG_CHANGED("player"), QUEST_LOG_UPDATE
C_SuperTrack.SetSuperTrackedQuestID(60)      -- SUPER_TRACKING_CHANGED
State.TurnInQuest(60)                        -- QUEST_TURNED_IN(60, xp, money), QUEST_REMOVED, QUEST_LOG_UPDATE
```

| Setter | Events |
| --- | --- |
| `SetQuests({ quest, ... })` | `QUEST_REMOVED(questID, false)` per quest gone, `QUEST_ACCEPTED(questID)` per new quest, then `QUEST_LOG_UPDATE` |
| `AddQuest(quest)` | `QUEST_ACCEPTED(questID)`, `QUEST_LOG_UPDATE` |
| `UpdateQuest(questID, fields)` | `UNIT_QUEST_LOG_CHANGED("player")`, `QUEST_LOG_UPDATE` |
| `RemoveQuest(questID)` | `SUPER_TRACKING_CHANGED` when it was super-tracked, `QUEST_REMOVED(questID, false)`, `QUEST_LOG_UPDATE` |
| `TurnInQuest(questID)` | `QUEST_TURNED_IN(questID, xp, money)`, then as `RemoveQuest` |
| `SetCompletedQuests({ questID, ... })` | none |
| `SetUnitQuests(unit, { questID, ... })` | `UNIT_QUEST_LOG_CHANGED(unit)` |

| Client call | Events |
| --- | --- |
| `C_QuestLog.AddQuestWatch(questID)` | `QUEST_WATCH_LIST_CHANGED(questID, true)` when it was not watched |
| `C_QuestLog.RemoveQuestWatch(questID)` | `QUEST_WATCH_LIST_CHANGED(questID, false)` |
| `C_SuperTrack.SetSuperTrackedQuestID(questID)`, `SetSuperTrackedUserWaypoint(bool)`, `ClearAllSuperTracked()` | `SUPER_TRACKING_CHANGED` when it changed; the waypoint only while a user waypoint is set |
| `C_QuestLog.SetSelectedQuest(questID)` | none |

- `C_QuestLog` (`GetNumQuestLogEntries`, `GetInfo`, `GetLogIndexForQuestID`,
  `GetQuestIDForLogIndex`, `GetTitleForQuestID`, `IsOnQuest`, `IsComplete`,
  `IsFailed`, `GetQuestObjectives`, `GetQuestDifficultyLevel`,
  `IsQuestTrivial`, `GetQuestTagInfo`, `GetSuggestedGroupSize`,
  `GetQuestsOnMap`, the watch functions, `IsPushableQuest`, `CanAbandonQuest`,
  `IsUnitOnQuest`, `GetAllCompletedQuestIDs`, `IsQuestFlaggedCompleted`, the
  selected quest), `C_SuperTrack`, `C_QuestInfoSystem.GetQuestClassification`,
  `GetQuestLink`, `GetQuestUiMapID`, `GetQuestLogIndexByID` and the detail
  readers (`GetQuestLogQuestText`, `GetQuestLogCompletionText`, the reward,
  choice, money and XP readers) answer from that state. Each call returns new
  tables.
- The log lists quests without a `header` first, then each header (in the
  order of its first quest) followed by its quests. Headers are never
  collapsed.
- New quests are watched (`Enum.QuestWatchType.Automatic`), as with the
  client's autoQuestWatch, unless `watched` is false. `AddQuestWatch` makes
  a watch manual and refuses more than `MAX_QUEST_WATCHES`.
- The detail readers read the quest given (a questID, or a log index for the
  two text readers), else the selected quest.
- `IsQuestTrivial` is true when the player's level exceeds the quest's
  difficulty level by more than `UnitQuestTrivialLevelRange("player")`,
  unless the quest sets `isTrivial`.
- `IsUnitOnQuest("player", id)` reads the log. Other units read the
  `quests` list that `SetUnitQuests` or a `State.SetGroup` member's `quests`
  field gives.
- `C_CurrencyInfo.GetCoinTextureString(copper, fontHeight?)` joins the
  client's `GOLD_AMOUNT_TEXTURE`, `SILVER_AMOUNT_TEXTURE` and
  `COPPER_AMOUNT_TEXTURE` for each amount above 0 (copper alone for 0), as
  Blizzard's GetMoneyString does.
- Blizzard's quest log calls: `SortQuests` and `SortQuestSortTypes` keep the
  log's order. `CollapseQuestHeader` and `ExpandQuestHeader` set a header's
  `isCollapsed`; stand-in: its quests stay in the rows, and no
  `QUEST_LOG_UPDATE` follows. A header `isOnMap` when one of its quests is on
  the map `C_QuestLog.SetMapForQuestPOIs` set. `IsTutorialFlagged(id)` reads
  `Mock.tutorialFlags`, false until a spec or `FlagTutorial` sets one.
- `QuestLogPushQuest(index)` only records the share. `State.GetQuests()`
  returns the log, watches, super-tracking, completed quests and shares for
  checks in specs.
- Stand-ins: the order of the events in one change is not verified against
  the client. `GetQuestsOnMap` lists a quest only on its own `uiMapID`, not on
  the parent maps. A header row's `questClassification` is Normal.

### Bags, items, trade and friends

`wowmock/items.lua` adds bags, the item catalog, the cursor, the trade window
and the friend list to `Mock.State`. Items are keyed by itemID. A bag is a
list of slots, each `nil` or `{ itemID, stackCount, isLocked, isBound }`.

```lua
State.SetItems({ [2589] = { name = "Linen Cloth", icon = 132889, quality = 1, maxStack = 200 } })
State.SetBags({ [0] = { { itemID = 2589, stackCount = 20 }, size = 16 } })
State.OpenTrade("Alt-Realm")            -- UnitName("npc") is "Alt", "Realm"; TRADE_SHOW
C_Container.PickupContainerItem(0, 1)   -- the stack is on the cursor, its slot locked
ClickTradeButton(1)                     -- GetTradePlayerItemLink(1) is the stack's link
State.CompleteTrade()                   -- the stack leaves the bag
```

| Setter | Events |
| --- | --- |
| `SetItems({ [itemID] = { name, icon, quality, itemType, itemSubType, equipLoc, classID, subClassID, maxStack, hasNoValue } })` | none |
| `SetBags({ [bagID] = { slot, ..., size = n? } })` | `BAG_UPDATE` per bag, `BAG_UPDATE_DELAYED` |
| `OpenTrade(name, unitFields?)` | `TRADE_SHOW` |
| `SetTradeTarget({ [slot] = { itemID, stackCount, isUsable, enchantment } }?, money?)` | `TRADE_TARGET_ITEM_CHANGED` per slot set or emptied, `TRADE_MONEY_CHANGED`, `TRADE_ACCEPT_UPDATE` |
| `AcceptTrade(accepted?)` | `TRADE_ACCEPT_UPDATE` (the partner's side); completes the trade when the player accepted already |
| `CloseTrade()` | `ITEM_LOCK_CHANGED` per offered stack, `TRADE_CLOSED` |
| `CompleteTrade()` | `TRADE_ACCEPT_UPDATE`, `UI_INFO_MESSAGE`, `TRADE_CLOSED`, `BAG_UPDATE` per changed bag, `BAG_UPDATE_DELAYED`, `PLAYER_MONEY` when money moved |
| `SetFriends({ FriendInfo, ... })` | `FRIENDLIST_UPDATE` |

- `C_Container.GetContainerItemInfo` returns the client's `ContainerItemInfo`
  table. The slot gives `stackCount`, `isLocked` and `isBound`, the item
  gives `itemName`, `iconFileID`, `quality` and `hyperlink`, and a slot may
  set any other field. `GetContainerNumSlots`, `GetContainerItemID` and
  `GetContainerItemLink` read the same bags.
- `C_Item.GetItemInfoInstant`, `GetItemIconByID` and `GetItemNameByID` take
  an itemID, an item link or a known item's name. An item not in the
  catalog returns nil.
- `PickupContainerItem` on a stack locks its slot (`ITEM_LOCK_CHANGED`) and
  puts it on the cursor (`CURSOR_CHANGED`, `CursorHasItem`, `GetCursorInfo`
  returns `"item", itemID, link`). On another slot with a stack on the
  cursor, it moves the stack there, adds it to the same item up to
  `maxStack`, or swaps the two. `ClearCursor` unlocks the stack. A locked
  slot cannot be picked up.
- `ClickTradeButton(i)` with a stack on the cursor puts it in trade slot
  `i`, and a stack already there goes back to its bag. With an empty cursor
  it picks the slot's stack up. Stacks in the trade stay locked in their
  bags. A change to the offer resets both accept states.
- `InitiateTrade(unit)` only records the request: answer it with
  `State.OpenTrade`. `CloseTrade` closes the window as `State.CloseTrade`
  does. `CompleteTrade` fires `UI_INFO_MESSAGE` with
  `LE_GAME_ERR_TRADE_COMPLETE` and `ERR_TRADE_COMPLETE`. Stand-in: no client
  data gives the engine's `LE_GAME_ERR_*` values, so the mock numbers the
  messages it fires from 1 (`Mock.GAME_MESSAGES`, `GetGameMessageInfo`).
- The client's trade functions act on the open trade, as `TradeFrame.xml`
  calls them. `AcceptTrade()` accepts for the player
  (`TRADE_ACCEPT_UPDATE(1, target)`), and completes the trade when the
  partner accepted already. `CancelTradeAccept()` takes the player's accept
  back. `CancelTrade()` closes the trade like `CloseTrade`.
  `C_TradeInfo.SetTradeMoney(copper)` sets the player's money in the trade
  (`PLAYER_TRADE_MONEY` and both accepts reset, only when it changed).
  `GetPlayerTradeMoney`, `GetTargetTradeMoney`, `GetTradeTargetItemInfo` and
  `GetTradeTargetItemLink` read the trade. Without a trade they do nothing
  or answer 0 and nil.
- Stand-ins: an empty trade slot answers `itemID` 0 (TradeFrame.lua compares
  it) and nil for the rest. `ClickTargetTradeButton` does nothing (the mock
  has no spell targeting), `C_TradeInfo.ShouldShowTradeOfferWarning` is
  false, the cursor holds no money (`GetCursorMoney` is 0), and the
  partner's items do not enter the bags when a trade completes.
- `SetFriends` fills missing `FriendInfo` fields with a connected level 60
  friend and puts online friends first. `C_FriendList.ShowFriends` fires
  `FRIENDLIST_UPDATE` on the next `Mock.RunTimers` or `Mock.Advance`.
- `Mock.Install` gives an empty 16 slot backpack, no other bags, no items
  and no friends. `State.GetTrade()` returns the open trade and the
  requested names, and `State.GetItems()` the bags, items, cursor and
  friends, for checks in specs.

### Blizzard's TradeFrame

Blizzard's own `TradeFrame` (Blizzard_UIPanels_Game's
`Mainline/TradeFrame.lua` and `.xml`) is not loaded by default. One call
loads it, and the Blizzard files it needs first, from the pinned source:

```lua
local Blizzard = require("wowmock.blizzard")

Blizzard.LoadTradeFrame()   -- returns TradeFrame; once per Mock.Install
State.OpenTrade("Alt")      -- TRADE_SHOW: TradeFrame_OnEvent shows it with ShowUIPanel
```

- It loads `GameTooltip.lua` after `TooltipDataHandler.lua` (in the other
  order, `Mixin` fails with "mixin 1 is nil"), Camelot's `NameUtil.lua`,
  `UnitFrame.lua` (`GetUnitName`), `Blizzard_ItemButton`,
  `Blizzard_MoneyFrame` and `Blizzard_UIParentPanelManager` with its
  `## Dep:` addons. `ShowUIPanel` places it as a left panel.
- The frame runs on the mock's trade state: `ClickTradeButton`,
  `State.SetTradeTarget` and both accepts update its slots and highlights,
  its Trade button calls `AcceptTrade`, and Cancel calls
  `CancelTradeAccept` or closes the trade. `TRADE_CLOSED` hides it.
- The fixture scenario `trade-frame` draws it:
  `luajit wowproof/cli.lua --config spec/fixtures/blizzard/wut.config.lua trade-frame`.
  The money frames, stack counts and item icons do not draw yet.

### Blizzard's world map

Blizzard's own world map (Blizzard_WorldMap, its map canvas and its data
providers) is not loaded by default. One call loads it, and the Blizzard
files it needs first, from the pinned source:

```lua
local Blizzard = require("wowmock.blizzard")

Blizzard.LoadWorldMap()   -- returns WorldMapFrame; once per Mock.Install
ToggleWorldMap()          -- shows it on the player's best map
Mock.Press("M")           -- TOGGLEWORLDMAP hides it again
```

- Blizzard_WorldMap ships only `Blizzard_WorldMap_Mainline.toc`.
  `Blizzard.Toc` and `Blizzard.Folder` read an addon's family TOC
  (`<Name>_Mainline.toc`) when it has no plain one.
- Besides its TOC dependencies it loads `GameTooltip.lua`, the panel
  manager addons, Blizzard_GamepadSoftCursor, Blizzard_ObjectAPI,
  Blizzard_FrameXMLUtil (MapUtil, QuestUtils), the PlayerMovementFrameFader,
  the slash command registry (the map pin command), Blizzard_POIButton's own
  files, and from Blizzard_UIPanels_Game the QuestMapFrame the map attaches,
  `WorldMapPOIQuantizer` and `BountyFrameType`. The micro menu does not load:
  `UpdateMicroButtons` does nothing.
- `ToggleWorldMap` shows and hides it through `ShowUIPanel` and
  `HideUIPanel`, and `hooksecurefunc("ToggleWorldMap", ...)` hooks run. M is
  bound to `TOGGLEWORLDMAP`, which does nothing before the map is loaded.
- The canvas shows the player's best map (`C_Map` state) and the data
  providers read the mock's state: the quest log's quests on that map get
  quest pins. Map art has one layer without textures. Content the mock has
  no data for (world quests, delves, invasions, pet tamers, dig sites, ...)
  answers empty lists and false.
- Stand-ins: `LE_FRAME_TUTORIAL_WORLD_MAP_FRAME` (the tutorial's bit in
  `closedInfoFrames`) is 1, `SetUIVisibility` only sets `Mock.uiVisible`,
  `C_ChatInfo.PerformEmote` records the map's READ emote in `Mock.emotes`, and
  `SetCursor` the cursor's name in `Mock.cursorShape`.

### Minimap

`wowmock/minimap.lua` gives the Minimap its engine. It works on the mock's
own Minimap and on the one Blizzard_Minimap makes.

```lua
Minimap:SetZoom(3)                 -- minimapZoom CVar; indoors it is minimapInsideZoom
C_Minimap.GetViewRadius()          -- 133.33 yards outdoors at zoom 3
Minimap:PingLocation(10, -5)       -- MINIMAP_PING("player", -5, 10)
State.SetTracking({ { name = "Find Herbs", spellID = 2383, active = true } })
State.SetMinimapBlips({ { name = "Peacebloom", y = -8840, x = 610 } })
State.GetMinimap()                 -- zoom, pings, blob settings, inset, tracking
```

- `GetZoomLevels` is 6. Outdoors and indoors each keep their own zoom, and
  `C_Minimap.GetViewRadius` reads the client's indoor or outdoor table.
- The blob setters (`SetQuestBlobRingScalar`, ...), `SetIconScale`, the
  rotate CVar (`rotateMinimap`, "0" at install), the inset and the ground and
  rotation switches keep their values.
- `C_Minimap.SetTracking` and `ClearAllTracking` fire
  `MINIMAP_UPDATE_TRACKING`. A stand-in: turning one spell on turns the other
  spells off.
- Unverified client details are off until a spec sets
  `Mock.minimapUnverified = true`: a view radius of 0 for
  `Mock.MINIMAP_ZOOM_FRAMES` (2) `Mock.Advance` steps after a zoom, and blips
  that answer `C_TooltipInfo.GetMinimapMouseover` within
  `Mock.MINIMAP_BLIP_HIT` (8) screen units. Off, no blip answers the mouse.

Blizzard's own cluster frames (`MinimapCluster`, its Minimap,
`GameTimeFrame`, `AddonCompartmentFrame`) come from the pinned source. Load
Blizzard's Settings table first:

```lua
Blizzard.Load("Blizzard_Settings_Shared", { files = { "Blizzard_Settings.lua" } })
Blizzard.Load("Blizzard_Minimap")
```

An addon that registers a settings category (`Settings.RegisterAddOnCategory`)
needs the whole Blizzard_Settings_Shared and the addons it needs first:

```lua
for _, name in ipairs(Blizzard.SETTINGS_ADDONS) do Blizzard.Load(name) end
Blizzard.Load("Blizzard_Minimap")
```

Both log in (`PLAYER_ENTERING_WORLD`) without errors.

The mock's own Minimap hides, and the global `Minimap` is Blizzard's. The
TOC's other dependencies (Blizzard_ActionBar, Blizzard_EditMode) do not load,
so `MinimapCluster` has no Edit Mode methods.

Regenerate a snapshot from a wow-ui-source checkout with
`luajit scripts/api-snapshot.lua [source dir] [output]`.

## Addons on the library

These addons pin wow-ui-testing in `.wut-version` and run their specs with
`wowtest`. The pins as of 2026-12-18:

| Addon | Repository | Pin | Notes |
| --- | --- | --- | --- |
| unit-frames | voshond/unit-frames | v0.7.3 | the reference setup: specs, render CLI, proofs |
| frames-ui-lib | voshond/frames-ui-lib | v0.7.3 | the FramesUI library and its gallery proofs |
| Account Manager | voshond/AccountManager | v0.7.3 | Blizzard's TradeFrame on request |
| Socialite | voshond/Socialite | v0.7.3 | Titan Panel pinned as a third-party addon |
| MagicMap | voshond/MagicMap | v0.1.8 | still on its own simulator; moving to the mock |
| Golddigger | voshond/Golddigger | none | own runner; moving to the mock |
| StateStrip | voshond/StateStrip | none | joins later |

Bartender4 and TradeSkillMaster are forks that merge upstream and stay
outside the library.

## Adopting in an addon

1. Copy `scripts/fetch-wut.sh` into the addon repo and pin the library:

   ```sh
   echo "<full commit SHA> # v0.1.0" > .wut-version
   echo ".wut/" >> .gitignore
   ```

2. Add `wut.config.lua` (or `tests/wut.config.lua`), see
   [Configuring wowtest](#configuring-wowtest). Third-party addons the addon
   runs inside go in `addons`, pinned by a git commit, or by URL and sha256
   for addons that only ship release zips:

   ```lua
   addons = {
   	{ name = "Titan", source = "owner/repo", ref = "<full commit SHA>", toc = "Titan/Titan.toc" },
   	{ name = "Other", url = "https://example.com/Other.zip", sha256 = "<64 hex digits>", toc = "Other/Other.toc" },
   },
   ```

   A release zip is checked against its sha256 and unzipped as it is. A repo
   without a config file needs no Lua to fetch.

3. Fetch and run:

   ```sh
   lib="$(bash scripts/fetch-wut.sh)"
   luajit "$lib/wowtest/cli.lua" -j
   ```

   `fetch-wut.sh` puts the library in `.wut/` and each addon in
   `.wut/addons/<name>/`, and does nothing when they already match their pins.
   It prints the library folder on stdout (and the `package.path` on stderr).
   While working on the library, `WUT_DIR=../wow-ui-testing` uses that checkout
   instead.

4. In specs, load third-party addons before the addon under test:

   ```lua
   local Loader = require("wowmock.loader")
   Loader.LoadAddon("Titan")
   Loader.LoadToc("MyAddon/MyAddon.toc", "MyAddon")
   ```

   `LoadAddon` loads the entry's `toc` (default `<name>.toc`), preferring the
   client's flavour TOCs (`Loader.tocSuffixes`: `_Vanilla`, `-Vanilla`,
   `_Classic`, `-Classic`). XML files load like the client's: scripts and
   includes in document order, virtual frames as templates `CreateFrame` can
   inherit, other frames built with their layers, anchors and scripts. Virtual
   `<Texture>`, `<FontString>`, `<Line>` and `<MaskTexture>` elements are
   templates regions inherit, in XML and through `CreateTexture`,
   `CreateFontString` and `CreateMaskTexture`. A `<MaskTexture>` masks the
   textures its `<MaskedTextures>` name by `childKey`, once its frame is built.
   Frames with `intrinsic="true"` are frame types `CreateFrame` and XML tags
   can name. A host can add its own Lua templates to `Mock.templates`
   (`name -> function(frame)`) and `Mock.regionTemplates`
   (`name -> function(region)`).

5. In CI, cache `.wut` keyed on the pins. The library is public, so the fetch
   needs no secret; the job's own token only spares GitHub's anonymous rate
   limit:

   ```yaml
   - uses: actions/cache@v4
     with:
       path: .wut
       key: wut-${{ hashFiles('.wut-version', 'wut.config.lua', 'tests/wut.config.lua') }}
   - run: bash scripts/fetch-wut.sh
     env:
       GITHUB_TOKEN: ${{ github.token }}
   ```

## Upgrading to v0.6.0

v0.6.0 drops protected calls in combat like the client, instead of raising
an error. A host's specs change this:

- A spec that expects an error from a protected call in combat checks
  `Mock.blockedCalls` instead, or sets `Mock.raiseBlockedCalls = true`.
- The parent of a protected frame is protected too, so its protected methods
  are dropped in combat as well. `IsProtected()` returns two values.

## Upgrading to v0.5.0

v0.5.0 opens Blizzard's own menus and static popups instead of keeping them
aside. A host's specs change this:

- `Mock.contextMenu` is gone: `MenuUtil.CreateContextMenu` opens Blizzard's
  menu. Pick its entries with `Mock.PickMenu(text)`, and check what is open
  with `Menu.GetManager():IsAnyMenuOpen()`.
- `StaticPopupDialogs` holds Blizzard's shared dialogs too, and
  `StaticPopup_Show` shows `StaticPopup1` to `4`. Answer them with
  `Mock.AcceptPopup(text)` and `Mock.CancelPopup()`.
- `frame:GetChildren()` returns child frames only, and `frame:GetRegions()` the
  frame's textures and font strings, as in the client.

## Upgrading to v0.4.0

v0.4.0 removes wowproof's SVG backend; v0.3.10 is the last release with it
(see `docs/research/raster-backend.md`). A host that still renders on `svg`
changes this:

- Remove `backend = "svg"` from `Proof.New` and `WOWPROOF_BACKEND=svg` from
  scripts and CI. Either one now stops `Proof.New` with an error. Every proof
  paints quads and writes `<name>.png` and `<name>.quads.txt`.
- Run the proof with `luajit` and install FreeType (`libfreetype.so.6`).
  Without them `Proof.New` raises an error instead of falling back to `svg`.
- Read `entry.quads` (the `.quads.txt` dump) where you read `entry.svg`, and
  diff the dump instead of the `.svg` file. The `png` option is gone: the PNG
  is always written.
- Drop `rsvg-convert` (librsvg) and fontconfig from the host's install steps,
  unless something else needs them. Keep ImageMagick.
- `Paint.Render` draws on `wowproof.quads.Context` by default, and the SVG
  helpers are gone: `Raster.SvgToPng`, `Raster.FontConfig`, `Raster.DataUri`,
  `Raster.Base64`, `Paint.AffineTransform`, `Paint.TextWidth` and
  `Paint.Chunks`.

## Upgrading from v0.2.2 or older

Since v0.3.0 the mock runs Blizzard's SharedXML instead of hand-written
copies, so specs that read the copies' internals need these changes
(`docs/research/consumer-triage-v0.3.md` lists every case found):

- Backdrops are Blizzard's `BackdropTemplateMixin`. Read
  `frame.backdropInfo` (the table passed to `SetBackdrop`, so identity checks
  work) instead of `frame.__state.backdrop`, and
  `{ frame:GetBackdropBorderColor() }` or `{ frame:GetBackdropColor() }`
  instead of `__state.backdropBorderColor` and `__state.backdropColor`.
  `GetBackdrop()` returns a copy with `""` for a missing `bgFile` or
  `edgeFile`, like the client. `__state.backdropRepeat` is gone: to see the
  texture coordinates recomputed, wrap `frame.SetupTextureCoordinates`.
- `AnchorUtil.CreateFlowLayout()` is Blizzard's: read `flow:GetLayoutAxis()`,
  not `flow.axis`.
- `Mock.objects` also holds the frames Blizzard's code creates while it
  loads (one of each type from `Blizzard_Menu`, `ModelPanningFrame`). To scan
  only an addon's objects, start after the count taken before it loads:
  `local first = #Mock.objects + 1`.
- Hosts that copied the library's contract checks: skip functions Blizzard's
  Lua defines (their `debug.getinfo(fn, "S").source` lies under
  `require("wowmock.blizzard").source`), look up `Enum.<Name>Meta` in
  `Mock.API.Snapshot().enumMeta[<Name>]`, and skip `Enum.GameMode` and
  `Enum.StoreError`, which only the glue docs have. See
  `spec/mock/contract_spec.lua`.
- Mouse state: `EnableMouse` and the other setters still record their calls,
  but prefer `IsMouseEnabled()`, `IsMouseClickEnabled()` and
  `IsMouseMotionEnabled()` to reading `__calls`.

## Rendering for agents

One command renders a proof scenario of the addon to a PNG. With options it
also writes the frame tree as text and draws an overlay of borders and anchor
points. Use it to check a UI change without a person or a game client.

### Add a scenario

1. Give `wut.config.lua` a `proof` section:

   ```lua
   proof = {
   	setup = "tests/proof/setup.lua",
   	scenarios = { "tests/proof/scenarios.lua" },
   },
   ```

   `setup` returns a wowproof instance (see
   [wowproof/README.md](wowproof/README.md)), a function that builds one, or a
   table with a `Proof()` function. `path` entries of the config apply.
2. Each scenario file returns a list of scenarios. `build` sets up the mock,
   loads the addon, brings the UI into the state to show and returns the
   frame to render:

   ```lua
   return {
   	{ name = "settings-open", build = function()
   		local ns = Helpers.LoadAddon() -- your spec helper: Mock.Install, LoadToc, events
   		ns.Settings:Open()
   		return ns.Settings.frame
   	end, options = { pad = 8, scale = 2 } },
   }
   ```

   A frame that belongs to `UIParent` (a menu, a modal) only shows when the
   scenario parents it to the returned frame.

### Render it

```sh
lib="$(bash scripts/fetch-wut.sh)"
luajit "$lib/wowproof/cli.lua" --list
luajit "$lib/wowproof/cli.lua" settings-open --tree --debug
luajit "$lib/wowproof/cli.lua" settings-open --at 2.5
luajit "$lib/wowproof/cli.lua"
```

- A name selects the scenario with exactly that name. If no scenario has that
  name, it selects every scenario whose name contains the text. Without a
  name the CLI renders every scenario and writes the contact sheet
  `index.html`.
- `--tree` also writes `<name>.tree.txt`.
- `--debug` draws a red border around each drawn region and a green dot on
  each of its anchor points.
- `--at SECONDS` advances the mock clock after `build` and before the render.
  Timers that come due, `OnUpdate` scripts and animations run. Use it for
  cooldowns, casts, fades, pulses, flipbooks and anything else that changes
  over time. A scenario can also call `Mock.Advance` in `build`, so two
  scenarios can show one frame at two times.
- `--out DIR` writes to `DIR` instead of the proof's folder (default
  `.proof/`).

The command exits 1 when a scenario fails (the error and traceback print),
and 2 on a usage or config error. An unknown name prints the scenario list.

### Read the result

```text
  ok   settings-open                            .proof/settings-open.png
       tree .proof/settings-open.tree.txt
       3 calls the mock did not implement: SetClampedToScreen x2, SetToplevel
```

- Open the PNG to see the render. Placeholders with dashed borders are art
  that wowproof could not resolve.
- The last line lists widget calls that the mock recorded but does not
  implement, with counts. The render ignores them. When the UI depends on one
  of them, the picture can be wrong without an error. Implement the method in
  `wowmock` or set the state in the scenario.
- The tree file has one line per region: its type and name, its rect in
  screen pixels (`x y w h` from the top left of the 1920x1080 screen), its
  strata and frame level (frames) or draw layer and sublevel (textures and
  font strings), and whether it is shown. Indented lines under it give its
  anchors and two warnings:

  ```text
  Frame PlayerFrame  x=10 y=20 w=200 h=60  MEDIUM level=1  shown
      anchor TOPLEFT to UIParent TOPLEFT 10,-20
      ! not implemented: SetClampedToScreen x2
    Texture .Background  x=10 y=20 w=200 h=60  BACKGROUND:0  shown
        anchor TOPLEFT to parent TOPLEFT 0,0
        anchor BOTTOMRIGHT to parent BOTTOMRIGHT 0,0
        ! size 50x50 stored, 200x60 from the anchors
  ```

  An unnamed region is shown by the key that holds it on its parent
  (`.Background`). If no key holds it, the tree shows its creation index
  (`#812`). Anchors refer to other regions in the same way. `unresolved` means
  that the anchors don't give a position, and the region does not draw.
  `! size` means that the anchors override a stored size. The header line
  converts screen pixels to PNG pixels.

## Driving an addon

One command loads the addon on the mocked client and runs a script of steps:
events, time, clicks, slash commands and keys. Each step prints a short
result. The script can print a frame tree, list errors and render a PNG, so
an agent can check a change in seconds without a spec.

### Add a driver setup

Give `wut.config.lua` a `driver` section. Its `setup` returns a function
that installs the mock, loads the addon and returns the addon's `ns` and,
optionally, the frame that `tree` and `render` use when a step names none:

```lua
driver = { setup = "tests/driver.lua" },
```

```lua
-- tests/driver.lua
return function()
	local ns = Helpers.LoadAddon() -- your spec helper: Mock.Install, LoadToc
	return ns, ns.MainFrame
end
```

The config's `path` and `setup` apply. `tree` and `render` also need the
`proof` section (see [Rendering for agents](#rendering-for-agents)).
`--scenario NAME` starts from a proof scenario's `build` instead of the
driver setup, and the scenario's frame is the default frame.

### Run a script

```sh
lib="$(bash scripts/fetch-wut.sh)"
luajit "$lib/wowmock/cli.lua" --run 'event PLAYER_ENTERING_WORLD true false; advance 2; click MyPanel.Close; slash /x on; tree MyPanel; errors; render .proof/out.png'
luajit "$lib/wowmock/cli.lua" --scenario settings-open --run 'wheel MyPanel.List -1; render .proof/scrolled.png'
```

Steps are apart by `;` or a new line:

| Step | What it does |
| --- | --- |
| `event NAME [ARG...]` | Fires the event. `12`, `true`, `false`, `nil` and `"quoted text"` become those values. |
| `advance SECONDS` | `Mock.Advance`: timers, `OnUpdate` scripts and animations run. |
| `click FRAME [BUTTON]` | `Mock.Click` at the frame's centre. |
| `drag FRAME DX DY [BUTTON]` | `Mock.Drag`. |
| `wheel FRAME [DELTA]` | `Mock.Wheel`, 1 (up) when no delta is given. |
| `cursor X Y` | `Mock.MoveCursor`, in screen units from the bottom left. |
| `slash LINE` | `Mock.Slash` with the rest of the step. |
| `press KEY` | `Mock.Press`. |
| `tree [FRAME]` | Prints the frame tree (see [Read the result](#read-the-result)). |
| `errors` | Lists the failed steps and the errors so far. |
| `render FILE [FRAME]` | Writes the PNG (and its `.quads.txt`) and lists the calls the mock did not implement. |
| `lua CODE` | Runs the rest of the script as Lua with `Mock`, `ns` and `frame`, and prints what it returns. `lua ns.db.shown` works without `return`. |

`FRAME` is a global name with the keys under it, for example `MyPanel.Close`.

```text
  ok   event PLAYER_ENTERING_WORLD true false 1 frame listens
  ok   advance 2                            GetTime() 102.0
  ok   click MyPanel.Close                  MyPanel.Close took the click
  ok   slash /x on                          SlashCmdList.X
       chat: X: on
  FAIL click MyPanel.Missing
    no frame MyPanel.Missing
  ok   errors                               1 error
       click MyPanel.Missing: no frame MyPanel.Missing
  ok   render .proof/out.png                .proof/out.png
7 steps, 1 failed, 1 errors
```

- A failing step prints its error and traceback, and the run goes on.
- What the addon prints shows under the step as `chat:` lines.
- The CLI sets `Mock.collectErrors`: an error in a script, timer or event,
  or one the addon hands to `geterrorhandler()`, does not stop the step, and
  `errors` lists it.
- The command exits 1 when a step failed or an error was collected, and 2 on
  a usage or config error.

## Client data

`clientdata/forever.json` pins everything taken from the client for one
build: the build and interface number, the Gethe/wow-ui-source commit, the
Gethe/wow-ui-textures art ref, and the checksums of the wago.tools
UiTextureAtlas, GlobalStrings, GlobalColor, UiMap, UiMapAssignment,
AreaTable and ManifestInterfaceData exports. Generated from it:

- `wowmock/snapshots/forever-<build>.lua`, the API snapshot
  (`scripts/api-snapshot.lua`)
- `clientdata/atlases/forever-<build>.lua`, an atlas table
  (`scripts/atlas_catalog.py`)
- `clientdata/globals/forever-<build>.lua`, the GlobalColor table and the
  GlobalStrings (`scripts/global_tables.py`). `Mock.Install` defines the
  strings as globals and answers `C_UIColor.GetColors()` from the colours.
- `clientdata/maps/forever-<build>.lua`, a map table: UiMaps, their
  assignments (where each map lies in the world) and their areas
  (`scripts/map_tables.py`). The position and `C_Map` functions read it.
- `clientdata/files/forever-<build>.lua`, a file table: the file data ID of
  each interface file path its scan names (`scripts/file_tables.py`).
  `GetFileIDFromPath` and `Texture:GetTextureFileID` read it; a path it lacks
  gives nil, as an unknown file does in the client.

The full atlas table is about 17k atlases and 3.3 MB, too large to commit, so
the lib only commits the atlases wowmock, its fixtures and the Blizzard addons
the mock loads use (every NineSlice layout among them). Sizes are the ones the
client reports: a member's override size, else its size on the UI's
1024-wide canvas (`-2x` art is half its texel size). Hosts keep their own
pinned subset, generated from the names their Lua and XML use, and add it in
their spec setup so `C_Texture.GetAtlasInfo` knows those atlases too:

```sh
python3 -B .wut/scripts/atlas_catalog.py --fetch --scan 'MyAddon/**/*.lua' 'MyAddon/**/*.xml' --output tests/proof/atlases.lua
```

```lua
local ClientData = require("wowmock.clientdata")
ClientData.Add("tests/proof/atlases.lua")
assets.atlases = function(name) return select(2, ClientData.Atlas(name)) end
```

The file table works the same way: the client has about 134k interface files,
so a host scans its own paths and adds the table:

```sh
python3 -B .wut/scripts/file_tables.py --fetch --scan 'MyAddon/**/*.lua' 'MyAddon/**/*.xml' --output tests/files.lua
```

The game has about 26k GlobalStrings (1.9 MB), so the lib's table keeps only
the strings wowmock, its fixtures and the Blizzard addons the mock loads use.
A host generates its own subset the same way and adds it in its spec setup:

```sh
python3 -B .wut/scripts/global_tables.py --fetch --scan 'MyAddon/**/*.lua' 'MyAddon/**/*.xml' --output tests/globals.lua
```

```lua
require("wowmock.clientdata").Add("tests/globals.lua")
```

The lib's map table keeps only the maps `wowmock` and its world spec name
(Elwynn Forest, Westfall, Stormwind City, Durotar and their parents). A host
keeps the UiMap IDs its sources mention as numbers, with their parents, their
assignments and their areas and subzones:

```sh
python3 -B .wut/scripts/map_tables.py --fetch --scan 'MyAddon/**/*.lua' 'tests/**/*.lua' --output tests/maps.lua
```

```lua
require("wowmock.clientdata").Add("tests/maps.lua")
```

`bash scripts/update-client-source.sh --sync` checks out the pinned
wow-ui-source into the gitignored `.client-source/forever` (CI does this, and
the API contract spec then regenerates the snapshot and compares it).
`Mock.Install` does the same on its first run when the checkout is missing or
on another commit.

## Bumping the client build

1. `bash scripts/update-client-source.sh [commit]` (default: the newest
   commit of the pin's branch; `ART_REF=<sha>` also repins the art). It syncs
   `.client-source/forever`, rewrites `clientdata/forever.json`, points
   `wowmock/api.lua` at the new snapshot, regenerates the snapshot and
   downloads the new build's atlas, GlobalStrings, GlobalColor and map exports
   to repin and regenerate their tables.
2. Review the snapshot diff: it is the client API change list. Fix the mock
   where `luajit wowtest/cli.lua -j` now fails.
3. Remove the previous build's snapshot, atlas, globals and map tables once no addon pins a
   lib version that needs them.
4. Commit and merge. Once the tests pass on `main`, the Release workflow tags
   the next patch version (tag a minor or major version by hand on the commit
   instead when it breaks compatibility). Each addon's Upstream workflow then
   proposes the bump of its `.wut-version`; regenerate their atlas, globals and map subsets with
   `--scan` where needed.

## License

[PolyForm Noncommercial 1.0.0](LICENSE).
