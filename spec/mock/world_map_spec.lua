local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock
local State = require("wowmock.state")
local Blizzard = require("wowmock.blizzard")

local ELWYNN = 1429

describe("Blizzard's world map", function()
	before_each(function()
		Mock.Install()
	end)

	it("reads an addon's family TOC when it has no plain one", function()
		assert.equals("Blizzard_WorldMap", Blizzard.Folder("Blizzard_WorldMap"))
		local toc = Blizzard.Toc("Blizzard_WorldMap")
		assert.same({ "Blizzard_MapCanvas", "Blizzard_SharedMapDataProviders", "Blizzard_HelpPlate" }, toc.dependencies)
		assert.is_true(#toc.files > 0)
		assert.is_not_nil(toc.files[#toc.files]:find("/Blizzard_WorldMap/Blizzard_WorldMap.xml$"))
	end)

	it("loads once and toggles through ToggleWorldMap and M without errors", function()
		Mock.collectErrors = true
		State.SetPosition(0, -9464, 62)
		local frame = Blizzard.LoadWorldMap()
		assert.equals(WorldMapFrame, frame)
		assert.equals(frame, Blizzard.LoadWorldMap())
		assert.is_false(frame:IsShown())
		local toggled = 0
		hooksecurefunc("ToggleWorldMap", function() toggled = toggled + 1 end)

		ToggleWorldMap()
		assert.is_true(frame:IsShown())
		assert.equals(ELWYNN, frame:GetMapID())
		Mock.Advance(0.5)
		ToggleWorldMap()
		assert.is_false(frame:IsShown())

		Mock.Press("M")
		assert.is_true(frame:IsShown())
		Mock.Advance(0.5)
		Mock.Press("M")
		assert.is_false(frame:IsShown())
		assert.equals(4, toggled)
		assert.same({}, Mock.errors)
	end)

	it("shows the player's quests on the map", function()
		Mock.collectErrors = true
		State.SetPosition(0, -9464, 62)
		State.SetQuests({ { questID = 60, title = "Kobold Candles", level = 7, header = "Elwynn Forest",
			uiMapID = ELWYNN, x = 0.35, y = 0.55,
			objectives = { { text = "Large Candle: 3/8", type = "item", numFulfilled = 3, numRequired = 8 } } } })
		Blizzard.LoadWorldMap()
		ToggleWorldMap()
		Mock.Advance(0.5)
		assert.same({}, Mock.errors)
		local pins = 0
		for _ in WorldMapFrame:EnumeratePinsByTemplate("QuestPinTemplate") do pins = pins + 1 end
		assert.equals(1, pins)
	end)

	it("takes quest log changes and a login with the map loaded", function()
		Mock.collectErrors = true
		Blizzard.LoadWorldMap()
		State.SetQuests({ { questID = 60, title = "Kobold Candles", level = 7, header = "Elwynn Forest", uiMapID = ELWYNN,
			x = 0.35, y = 0.55 } })
		Mock.FireEvent("PLAYER_LOGIN")
		Mock.FireEvent("PLAYER_ENTERING_WORLD", true, false)
		ToggleWorldMap()
		State.UpdateQuest(60, { isComplete = true })
		State.RemoveQuest(60)
		Mock.Advance(0.5)
		assert.same({}, Mock.errors)
		assert.is_false(IsTutorialFlagged(55))
		Mock.tutorialFlags[55] = true
		assert.is_true(IsTutorialFlagged(55))
	end)

		it("does nothing on M before it is loaded", function()
		Mock.Press("M")
		assert.is_nil(rawget(_G, "WorldMapFrame"))
	end)
end)

describe("Blizzard's world map with the settings and minimap loaded", function()
	before_each(function()
		Mock.Install()
		Mock.InstallUI()
		for _, name in ipairs(Blizzard.SETTINGS_ADDONS) do Blizzard.Load(name) end
		Blizzard.Load("Blizzard_Minimap")
		Blizzard.LoadWorldMap()
		Mock.collectErrors = true
	end)

	it("loads Blizzard's code untainted, so its secure wrappers exist", function()
		assert.equals("function", type(GamepadFrameControlsManagerMixin.FrameShown))
		ShowUIPanel(WorldMapFrame)
		assert.is_true(WorldMapFrame:IsShown())
		HideUIPanel(WorldMapFrame)
		assert.is_false(WorldMapFrame:IsShown())
		Mock.Press("M")
		assert.is_true(WorldMapFrame:IsShown())
		assert.same({}, Mock.errors)
	end)

	it("lets an addon's ToggleWorldMap hook hide the map", function()
		local tainted
		hooksecurefunc("ToggleWorldMap", function()
			tainted = not issecure()
			if WorldMapFrame:IsShown() then HideUIPanel(WorldMapFrame) end
		end)
		Mock.Press("M")
		assert.is_true(tainted)
		assert.is_false(WorldMapFrame:IsShown())
		assert.same({}, Mock.errors)
	end)
end)

describe("Blizzard's minimap at login", function()
	before_each(function()
		Mock.Install()
	end)

	it("logs in without errors, with only Blizzard_Settings.lua or the whole settings addon", function()
		Mock.collectErrors = true
		Blizzard.Load("Blizzard_Settings_Shared", { files = { "Blizzard_Settings.lua" } })
		Blizzard.Load("Blizzard_Minimap")
		Mock.FireEvent("PLAYER_ENTERING_WORLD", true, false)
		assert.same({}, Mock.errors)
	end)

	it("lets addons register settings categories with the whole Blizzard_Settings_Shared", function()
		for _, name in ipairs(Blizzard.SETTINGS_ADDONS) do Blizzard.Load(name) end
		Blizzard.Load("Blizzard_Minimap")
		Mock.collectErrors = true
		Mock.FireEvent("PLAYER_ENTERING_WORLD", true, false)
		local category = Settings.RegisterVerticalLayoutCategory("Spec Addon")
		Settings.RegisterAddOnCategory(category)
		assert.same({}, Mock.errors)
	end)
end)
