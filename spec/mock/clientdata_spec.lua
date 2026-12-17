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

	it("answers GetFileIDFromPath and GetTextureFileID from the pinned file table", function()
		Mock.Install()
		assert.equals(137057, GetFileIDFromPath("Interface\\Tooltips\\UI-Tooltip-Border"))
		assert.equals(137057, GetFileIDFromPath("interface/tooltips/ui-tooltip-border.blp"))
		assert.is_nil(GetFileIDFromPath("Interface\\NoSuchFolder\\NoSuchFile"))
		local texture = UIParent:CreateTexture()
		texture:SetTexture("Interface\\Tooltips\\UI-Tooltip-Border")
		assert.equals(137057, texture:GetTextureFileID())
		texture:SetTexture(136235)
		assert.equals(136235, texture:GetTextureFileID())
		texture:SetAtlas("!AdventuresFrame-Left")
		assert.equals(3463363, texture:GetTextureFileID())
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

	it("answers C_Texture.GetAtlasInfo from the pinned atlas table, case-insensitively", function()
		Mock.Install()
		assert.same({
			elementName = "UI-Frame-Metal-CornerTopLeft", file = 2406979, width = 75, height = 75, rawSize = { x = 75, y = 75 },
			leftTexCoord = 0.001953125, rightTexCoord = 0.294921875, topTexCoord = 0.001953125, bottomTexCoord = 0.294921875,
			tilesHorizontally = false, tilesVertically = false,
		}, C_Texture.GetAtlasInfo("ui-frame-metal-cornertopleft"))
		assert.is_true(C_Texture.GetAtlasInfo("_UI-Frame-Metal-EdgeTop").tilesHorizontally)
		assert.is_nil(C_Texture.GetAtlasInfo("WUT-No-Such-Atlas"))
	end)

	it("sizes SetAtlas(name, true) from the pinned table, unless Mock.atlasInfo overrides the atlas", function()
		Mock.Install()
		local texture = CreateFrame("Frame"):CreateTexture()
		texture:SetAtlas("UI-Frame-Metal-CornerTopLeft", true)
		assert.same({ 75, 75 }, { texture:GetSize() })
		Mock.atlasInfo["UI-Frame-Metal-CornerTopLeft"] = { width = 10, height = 12, tilesV = true }
		texture:SetAtlas("UI-Frame-Metal-CornerTopLeft", true)
		assert.same({ 10, 12 }, { texture:GetSize() })
		assert.is_true(texture:GetVertTile())
		local info = C_Texture.GetAtlasInfo("UI-Frame-Metal-CornerTopLeft")
		assert.same({ 0, 1, 0, 1 }, { info.leftTexCoord, info.rightTexCoord, info.topTexCoord, info.bottomTexCoord })
	end)

	it("adds a host's atlas table", function()
		local path = os.tmpname()
		local handle = assert(io.open(path, "w"))
		handle:write(string.format('return { build = %q, atlases = { ["WUT-Host-Atlas"] = { file = 1, width = 20, height = 10,'
			.. ' left = 0, right = 0.5, top = 0, bottom = 1, tilesH = false, tilesV = false } } }', BUILD))
		handle:close()
		ClientData.Add(path)
		Mock.Install()
		os.remove(path)
		local info = C_Texture.GetAtlasInfo("wut-host-atlas")
		assert.same({ "WUT-Host-Atlas", 20, 0.5 }, { info.elementName, info.width, info.rightTexCoord })
		assert.equals(75, C_Texture.GetAtlasInfo("UI-Frame-Metal-CornerTopLeft").width)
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
