local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock
local Blizzard = require("wowmock.blizzard")
local ClientData = require("wowmock.clientdata")

local BUILD = Mock.API.DEFAULT_BUILD:match("%-([%d.]+)$")

describe("wowmock client data", function()
	it("defines the pinned build's GlobalStrings", function()
		Mock.Install()
		assert.equals("%d |4Day:Days;", DAYS_ABBR)
		assert.equals("Horde", FACTION_HORDE)
		assert.equals("%d Gold", GOLD_AMOUNT)
	end)

	it("answers C_UIColor.GetColors from the GlobalColor table and makes its colour globals", function()
		Mock.Install()
		local colors = C_UIColor.GetColors()
		assert.equals("NORMAL_FONT_COLOR", colors[1].baseTag)
		assert.same({ r = 1, g = 210 / 255, b = 0, a = 1 }, colors[1].color)
		assert.same({ 1, 41 / 255, 52 / 255, 1 }, { PLAYER_FACTION_COLOR_HORDE:GetRGBA() })
		assert.equals("|cffff2934", PLAYER_FACTION_COLOR_HORDE_CODE)
		assert.equals("|cff171730", TOOLTIP_DEFAULT_BACKGROUND_COLOR_CODE)
	end)

	it("adds a host's strings and refuses a table of another build", function()
		local function Table(build, name)
			local path = os.tmpname()
			local handle = assert(io.open(path, "w"))
			handle:write(string.format('return { build = %q, colors = {}, strings = { %s = "Host" } }', build, name))
			handle:close()
			return path
		end
		local host, stale = Table(BUILD, "WUT_HOST_STRING"), Table("0.0.0.1", "WUT_STALE_STRING")
		assert.has_error(function() ClientData.Add(stale) end)
		ClientData.Add(host)
		ClientData.Add(host)
		Mock.Install()
		os.remove(host)
		os.remove(stale)
		assert.equals("Host", WUT_HOST_STRING)
		assert.equals("Horde", FACTION_HORDE)
		assert.is_nil(rawget(_G, "WUT_STALE_STRING"))
	end)

	it("loads SharedColorConstants.lua from the pinned source, when present", function()
		local version = io.open(".client-source/forever/version.txt")
		if not version then
			assert.is_nil(os.getenv("WUT_REQUIRE_CLIENT_SOURCE"), "run bash scripts/update-client-source.sh --sync")
			return
		end
		version:close()
		local dir = Blizzard.dir
		Blizzard.dir = ".client-source/forever/Interface/AddOns"
		Mock.Install()
		Blizzard.Install()
		Blizzard.Load("Blizzard_SharedXMLBase", { files = { "Color.lua" } })
		Blizzard.Load("Blizzard_SharedXML", { files = { "SharedColorConstants.lua" } })
		Blizzard.dir = dir
		assert.equals(PLAYER_FACTION_COLOR_HORDE, PLAYER_FACTION_COLORS[0])
		assert.equals("ffff2934", PLAYER_FACTION_COLORS_HEX[0])
		assert.equals(FACTION_RED_COLOR, FACTION_BAR_COLORS[1])
	end)
end)
