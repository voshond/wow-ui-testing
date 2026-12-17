-- A render CLI config without specs: only the proof section.
return {
	proof = {
		setup = "spec/fixtures/proof/setup.lua",
		scenarios = { "spec/fixtures/proof/scenarios.lua" },
	},
}
