-- A driver CLI config: the driver section, and the proof section tree,
-- render and --scenario use.
return {
	proof = {
		setup = "spec/fixtures/proof/setup.lua",
		scenarios = { "spec/fixtures/proof/scenarios.lua" },
	},
	driver = { setup = "spec/fixtures/driver/setup.lua" },
}
