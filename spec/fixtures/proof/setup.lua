local Helpers = require("spec.mock.helpers")
local Proof = require("wowproof")
local MockState = require("wowproof.adapters.mock_state")

local Mock = Helpers.Mock

return {
	Proof = function()
		return Proof.New({
			adapter = MockState({
				isSecret = Mock.IsSecret,
				reveal = function(value) return value.secretValue end,
				objects = function() return Mock.objects end,
				globals = _G,
			}),
			outDir = ".proof/fixture",
			png = false,
			title = "Fixture",
		})
	end,
}
