# Consumer spec triage on v0.3.x

WAP-39, 2026-12-17. Every unit-frames and frames-ui-lib spec that failed on
wow-ui-testing main is sorted into one of two verdicts:

- Library bug: the library broke a promise it makes. It is fixed in the
  library, with a spec.
- Spec coupling: the spec reads mock internals or copies an older library
  check. The mock now runs Blizzard's real code, or matches the client more
  closely. The consumer changes its spec. The README section "Upgrading from
  v0.2.2 or older" says what to change.

## Runs

Consumers were read from scratch clones and never changed: unit-frames at
`d125985`, frames-ui-lib at `53d7dbe`. Both pin v0.1.8 today. Each suite ran
alone in a memory-capped scope:
`systemd-run --user --scope -p MemoryMax=6G -p MemorySwapMax=0 luajit tests/run.lua -j 2`.
Unit-frames workers peak near 2 GB each, so `-j 4` overran the cap (WAP-42).

| Library | unit-frames | frames-ui-lib |
| --- | --- | --- |
| main `a8d80fd` (v0.3.2) | 1204 passed, 37 failed | 281 passed, 6 failed |
| this branch (main `c1848bb` + call recording fix) | 1209 passed, 32 failed | 286 passed, 1 failed |

Main `c1848bb` already has WAP-31 (`b7f345b`), which fixed the second
library bug below.

## Library bugs

1. **Setters the mock implemented stopped recording their calls.** v0.1.12 to
   v0.2.4 gave 35 setters real state (`EnableMouse`, `SetMultiLine`,
   `SetTextInsets`, `SetWordWrap`, `SetShadowOffset`, `SetShadowColor`,
   `SetHorizTile`, `SetVertTile`, ...). Before, the mock only recorded them in
   `obj.__calls`. The README documents `__calls` as something tests read, and
   `wowmock/animation.lua` already keeps calls recorded "as before the mock
   implemented them". Fix: `wowmock/init.lua` `STILL_RECORDED` records these
   calls again and keeps the state. Spec: `spec/mock/pixels_spec.lua`, "keeps
   mouse state and still records the calls".
2. **Intrinsic XML frames became global frames.** SharedXML declares
   `ScrollingMessageFrame`, `EventFrame`, `EventButton` and others with
   `intrinsic="true"`. The client makes a frame type from them, never a frame.
   The mock built a shown, parentless `ScrollingMessageFrame` with an
   `OnUpdate`, which range_spec took for the addon's polling frame. Fixed by
   WAP-31 (`b7f345b`, PR #31). Spec: `spec/mock/xml_spec.lua`. This branch first
   had its own fix (`604476f`), dropped for WAP-31's.

## Spec coupling

| Cause | Library change |
| --- | --- |
| A. Reads `frame.__state.backdrop`, `__state.backdropBorderColor` or `__state.backdropRepeat`, fields of the hand-written backdrop copy | WAP-28 `214f16c` (v0.3.0): Blizzard's `BackdropTemplateMixin` runs instead |
| B. Expects `GetBackdrop().edgeFile` to be nil without an edge | WAP-28 `214f16c`: Blizzard's `GetBackdrop` fills `""`, like the client |
| C. Reads `flow.axis` of the old `AnchorUtil.CreateFlowLayout` stand-in | WAP-28 `214f16c`: Blizzard's `FlowLayoutMixin` keeps `layoutAxis` |
| D. Scans all of `Mock.objects`, which now holds frames Blizzard's code makes at load | WAP-28 `214f16c`: `Blizzard_Menu/Compositor.lua:191` makes one frame of each type, `ModelPanningFrame` has an `OnUpdate` |
| E. Copies the library's contract checks from before v0.3.0 | WAP-28 `214f16c` (Blizzard functions in `_G`), `75e1bbe` (`Enum.<Name>Meta` in `snapshot.enumMeta`), `c93e017` (glue-only enums) |

## Every failing spec

L = library bug, C = spec coupling. Path is under `tests/spec/`. "Line" is
where the spec fails on main.

### unit-frames (37)

| Spec | Line | Cause | Verdict | After fix |
| --- | --- | --- | --- | --- |
| Collapsing icon row anchors health to the row's viewport | auras/aura_bar_collapse_spec.lua:110 | `EnableMouse` not in `__calls` | L1 | passes |
| Cropped aura icon row keeps square artwork centred | auras/aura_bar_spec.lua:68 | `EnableMouse` not in `__calls` | L1 | passes |
| Cropped aura icon row styles a row background | auras/aura_bar_spec.lua:111 | `GetBackdrop().edgeFile` is `""` | C-B | fails |
| ClickGrid Workbench binds spells dropped onto a grid line | clickgrid/clickgrid_workbench_spec.lua:579 | `__state.backdropBorderColor` | C-A | fails |
| Bar adds the border inside the root frame | components/components_spec.lua:167 | `__state.backdrop` | C-A | fails |
| Castbar puts icon and bar inside its own border | components/components_spec.lua:324 | `__state.backdrop` | C-A | fails |
| Backdrop uses the chamfered tooltip border | components/components_spec.lua:369 | `__state.backdrop` | C-A | fails |
| Backdrop passes equal settings as the same info table | components/components_spec.lua:385 | `__state.backdrop` | C-A | fails |
| Backdrop recomputes fixed-size texture coordinates | components/components_spec.lua:400 | `__state.backdrop`, `__state.backdropRepeat` | C-A | fails |
| Client API contract mocks only documented or Blizzard-defined global functions | contract/api_contract_spec.lua:55 | no Blizzard-source filter | C-E | fails |
| Client API contract uses the client's enum values | contract/api_contract_spec.lua:91 | `Enum.*Meta` not looked up in `enumMeta` | C-E | fails |
| Elite & rare border colours the border gold, silver or plain | units/elite_border_spec.lua:48 | `__state.backdropBorderColor` | C-A | fails |
| Elite & rare border leaves secret classifications plain | units/elite_border_spec.lua:55 | `__state.backdropBorderColor` | C-A | fails |
| Elite & rare border lets the dead tint blend over the elite colour | units/elite_border_spec.lua:70 | `__state.backdropBorderColor` | C-A | fails |
| Elite & rare border Workbench preview follows the sample classification | units/elite_border_spec.lua:87 | `__state.backdropBorderColor` | C-A | fails |
| Pending DoT damage hatches each DoT with a repeating stripes texture | units/pending_damage_spec.lua:253 | `SetHorizTile` not in `__calls` | L1 | passes |
| Out-of-range opacity uses events for group mode | units/range_spec.lua:138 | picks the intrinsic `ScrollingMessageFrame` as its driver | L2, then C-D | fails at :154: now picks Blizzard's hidden `ModelPanningFrame` |
| Player resting indicators fades to yellow and back | units/resting_spec.lua:34 | `__state.backdropBorderColor` | C-A | fails |
| Resting Workbench preview holds static colour | units/resting_spec.lua:119 | `__state.backdropBorderColor` | C-A | fails |
| Dead & ghost looks turns a dead unit's frame ghostly | units/unit_state_spec.lua:47 | `__state.backdropBorderColor` | C-A | fails |
| Dead & ghost looks covers a ghost's single health point | units/unit_state_spec.lua:47 | `__state.backdropBorderColor` | C-A | fails |
| Dead & ghost looks turns an offline unit's frame grey | units/unit_state_spec.lua:47 | `__state.backdropBorderColor` | C-A | fails |
| Dead & ghost looks redraws on the player's death events | units/unit_state_spec.lua:59 | `__state.backdropBorderColor` | C-A | fails |
| Dead & ghost looks counts an opaque state as alive | units/unit_state_spec.lua:59 | `__state.backdropBorderColor` | C-A | fails |
| Dead & ghost looks follows its settings | units/unit_state_spec.lua:59 | `__state.backdropBorderColor` | C-A | fails |
| Dead & ghost looks takes the ghost colour from the theme | units/unit_state_spec.lua:34 | cascade: the offline test fails at line 47 before it restores the spec's `GHOST` colour | C-A | fails |
| Dead & ghost looks survives restyling | units/unit_state_spec.lua:34 | same cascade | C-A | fails |
| Dead & ghost looks lets a ready check tint draw over it | units/unit_state_spec.lua:34 | same cascade | C-A | fails |
| Player buffs and debuffs delegates right-click cancellation | units/units_spec.lua:368 | `EnableMouse` not in `__calls` | L1 | passes |
| Player buffs and debuffs gives every icon a themed frame | units/units_spec.lua:429 | `__state.backdrop` | C-A | fails |
| Player buffs and debuffs toggles dispel colouring | units/units_spec.lua:617 | `__state.backdrop` | C-A | fails |
| Player buffs and debuffs tints all eight themed border pieces | units/units_spec.lua:626 | `__state.backdrop` | C-A | fails |
| Player buffs and debuffs re-registers dispel textures | units/units_spec.lua:675 | `__state.backdropBorderColor` | C-A | fails |
| Player buffs and debuffs updates the engine palette | units/units_spec.lua:694 | `__state.backdropBorderColor` | C-A | fails |
| Aura samples keeps sample icons non-interactive | units/units_spec.lua:793 | `EnableMouse` not in `__calls` | L1 | passes |
| Aura samples uses the configured placement | units/units_spec.lua:825 | `ufFlow.axis` | C-C | fails |
| Aura samples previews custom type colours | units/units_spec.lua:852 | `__state.backdropBorderColor` | C-A | fails |

### frames-ui-lib (6)

| Spec | Line | Cause | Verdict | After fix |
| --- | --- | --- | --- | --- |
| TextBox edits several lines in a scroll frame | components_spec.lua:790 | `SetMultiLine` not in `__calls` | L1 | passes |
| TextBox puts its scroll area flush inside the border | components_spec.lua:806 | `SetTextInsets` not in `__calls` | L1 | passes |
| Lists numbers its items | components_spec.lua:834 | `SetWordWrap` not in `__calls` | L1 | passes |
| Select previews draws a texture strip behind an option's label | components_spec.lua:2340 | `SetShadowOffset` not in `__calls` | L1 | passes |
| NavList backing shades header text | components_spec.lua:2803 | `SetShadowOffset`, `SetShadowColor` not in `__calls` | L1 | passes |
| ProgressBar fills value / max of its track's fill | questlog_spec.lua:35 | `Types()` scans all `Mock.objects`, and Blizzard's menu compositor made a `StatusBar` | C-D | fails |

## Fixes left for the consumers

The exact edits, with file and line, are in WAP-35 (unit-frames) and WAP-36
(frames-ui-lib).
