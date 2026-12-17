# Agent notes

- This is a library used by several addon repos. Nothing in `wowproof/`,
  `wowtest/`, `wowmock/` or `clientdata/` may name an addon that uses it;
  `wowproof/spec/package_spec.lua` and `spec/package_names_spec.lua` fail if
  one does. Generated snapshots (`wowmock/snapshots/`) and GlobalStrings
  (`clientdata/globals/`) are exempt: they hold Blizzard's own identifiers
  (`EditModeUnitFrameSystemMixin`, `BINDING_NAME_SWAPUNITFRAMES`), so check with
  `grep -ri --exclude-dir=snapshots --exclude-dir=globals ...`.
- Code is Lua 5.1 compatible. Only `wowproof/blp.lua`, the quad painter
  (`wowproof/quads.lua`, `rasterize.lua`, `glyphs.lua`) and the text measurer
  (`wowproof/text.lua`), and anything that requires them, may use LuaJIT's ffi.
  wowmock loads the measurer through `pcall(require, ...)` and falls back to
  an estimate without it. Anything MagicMap loads through lupa
  (the API snapshot and its contract) must stay plain Lua 5.1.
- Run the specs from the repository root with `luajit wowtest/cli.lua -j`
  (see `luajit wowtest/cli.lua --help` for filters).
- `wowproof/cli.lua` renders one proof scenario (README, Rendering for agents).
  Try changes to it on the fixture:
  `luajit wowproof/cli.lua --config spec/fixtures/proof/wut.config.lua panel --tree --debug --at 3`.
- `wowmock/cli.lua` drives an addon with a script of steps (README, Driving
  an addon). Try changes to it on the fixture:
  `luajit wowmock/cli.lua --config spec/fixtures/driver/wut.config.lua --run 'event PLAYER_ENTERING_WORLD; advance 2; click DriverAddonPanel.Button; tree; errors'`.
- Generated output (`.proof/`, `.proof-art/`, `.client-source/`) is never committed.
- `Mock.Install` loads Blizzard_SharedXMLBase and Blizzard_SharedXML from
  `.client-source/forever` (it syncs it when missing). Don't hand-write a copy
  of anything those addons define: check `luajit scripts/blizzard-survey.lua`
  stays at 0 failing files, and add engine stand-ins (C functions, `C_*`
  namespaces) instead.
- Client build pins live in `clientdata/<flavor>.json`; bump them only with
  `scripts/update-client-source.sh` (see README, Bumping the client build).
- Consumers pin commit SHAs; tag releases with semver (`v0.1.0`) for humans and
  keep changes backwards compatible within a minor version.
- License: PolyForm Noncommercial 1.0.0.
