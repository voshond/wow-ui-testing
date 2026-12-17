local Mock = require("wowmock")
local Proof = require("wowproof")
local MockState = require("wowproof.adapters.mock_state")
local Art = require("wowproof.sources.wow_ui_textures")

local function Pin()
	local handle = assert(io.open("clientdata/forever.json"))
	local ref = handle:read("*a"):match('"art"%s*:%s*{[^}]-"ref"%s*:%s*"(%x+)"')
	handle:close()
	return ref
end

return {
	Proof = function()
		return Proof.New({
			adapter = MockState({
				isSecret = Mock.IsSecret,
				reveal = function(value) return value.secretValue end,
				objects = function() return Mock.objects end,
				globals = _G,
			}),
			outDir = ".proof/blizzard",
			title = "Blizzard templates",
			assets = {
				textures = Art({ ref = Pin(), dir = ".proof-art", fetch = true, token = os.getenv("GITHUB_TOKEN") }),
			},
		})
	end,
}
