-- Proof of Blizzard templates loaded from the pinned wow-ui-source checkout
-- (bash scripts/update-client-source.sh --sync), drawn with the pinned art.
return {
	proof = {
		setup = "spec/fixtures/blizzard/setup.lua",
		scenarios = { "spec/fixtures/blizzard/scenarios.lua" },
	},
}
