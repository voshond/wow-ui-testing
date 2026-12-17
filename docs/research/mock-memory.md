# Memory per spec process (WAP-43)

Measured on i9arch (16 GB) on 2026-12-17. Every consumer suite ran alone in
`systemd-run --user --scope -p MemoryMax=6G -p MemorySwapMax=0`. Per-file
peaks come from `wowtest --times` (each worker's VmHWM). Scope peaks come
from the scope's `memory.current`, sampled every second.

## Cause

`Mock.Install` itself does not grow. Thirty bare installs in one process keep
16 MB live, and twenty full unit-frames loads keep 29 MB live. The memory went
to three places:

1. **The previous client stayed alive.** Named widgets of the previous install
   stayed in `_G` (for example `UnitFramesClickGridraid`). Each one reaches the
   previous `UIParent` through `__state.parent`, and through it every widget,
   timer and closure of that client. The old client went away only when a new
   widget took the same name. LuaJIT's compiled traces also hold the tables
   and closures they were specialised on. Without `jit.flush()` the old client
   survived a full collect in about two of three runs.
2. **Recorded calls.** Every call that `__calls` records was its own table,
   about 170 bytes each. One workbench test records 5.3 million calls (1.35M
   `SetFont`, 0.8M `SetShadowOffset`, 0.55M `SetAlpha`).
3. **The addon's own client.** One clickgrid test builds 139k widgets, and the
   largest workbench test builds 395k widgets (306k textures, about 250k of
   them FramesUI art). The client would build the same widgets. Each costs
   about 1 to 3 KB in the mock, and LuaJIT's collector lets the heap grow to
   about twice the live data before it runs.

## Fixes

- `Mock.Install` removes the previous install's named widgets from `_G`,
  runs `jit.flush()` and a full collect. The flush costs no measurable time.
- Widgets record calls into a flat log (`__log`). The first read of
  `obj.__calls` builds the usual list of `{ method, args... }`.
- `wowtest --times` prints each worker's peak MB.

Tried and left out:

- A lower GC pause saved 10 to 15% at pause 100.
- Emptying the old client's widgets would change behaviour for a spec that
  still holds one.

## Results

| Suite | Before | After |
| --- | --- | --- |
| Library, largest worker | 52 MB | 35 MB |
| unit-frames, `workbench_spec` worker | 4060 MB | 3269 to 3726 MB |
| unit-frames, `clickgrid_workbench_spec` worker | 2287 MB | 894 to 905 MB |
| unit-frames, every other worker | up to 1652 MB | up to 857 MB |
| unit-frames scope, whole run | 6013 MB at `-j 2` | 3735 MB at `-j 4` |
| frames-ui-lib scope, `-j 4` | 210 MB | 112 MB |
| Socialite scope, `-j 4` | 58 MB | 31 MB |

All three consumer suites give the same failures with and without the fixes:
unit-frames 1237/4, frames-ui-lib 286/1 and Socialite 30/0 against `main` at
`8553df5`. Against `bcab9ef`, unit-frames passed 1241/1241 both before and after.

The 600 MB per worker target is not reached for every file. 8 of 132
unit-frames files stay above it (21 before): `workbench_spec`, and 7
clickgrid files at 646 to 905 MB. A clickgrid spec's own client needs 250 to 420 MB live.
The spec's locals keep the previous test's client alive until `before_each`
replaces them, and the collector adds its headroom on top. The mock can't free
any of that without changing behaviour. `workbench_spec` is one test that
sweeps every control of every entry. WAP-44 checks whether that sweep reuses
its widgets.

Safe parallelism on a 16 GB machine: `-j 4` inside a 6 GB scope.
