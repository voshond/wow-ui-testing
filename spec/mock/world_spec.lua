local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock
local State = require("wowmock.state")

-- UiMap IDs of the pinned build (clientdata/maps/ keeps them for this spec).
local AZEROTH, EASTERN_KINGDOMS, KALIMDOR = 947, 1415, 1414
local ELWYNN, WESTFALL, STORMWIND, DUROTAR = 1429, 1436, 1453, 1411
-- Goldshire's world position and where the client puts it on Elwynn's map.
local GOLDSHIRE = { y = -9464, x = 62 }
local GOLDSHIRE_ON_ELWYNN = { x = 0.4245, y = 0.6586 }

describe("wowmock world and map state", function()
	local seen

	local function Seen()
		local events = seen
		seen = {}
		return events
	end

	before_each(function()
		Mock.Install()
		seen = {}
		local frame = CreateFrame("Frame")
		for _, event in ipairs({ "PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA", "ZONE_CHANGED",
			"ZONE_CHANGED_INDOORS", "MINIMAP_UPDATE_ZOOM", "PLAYER_STARTED_MOVING", "PLAYER_STOPPED_MOVING",
			"TAXI_NODE_STATUS_CHANGED", "REQUEST_CEMETERY_LIST_RESPONSE", "AREA_POIS_UPDATED", "VIGNETTES_UPDATED",
			"MAP_EXPLORATION_UPDATED", "QUESTLINE_UPDATE" }) do
			frame:RegisterEvent(event)
		end
		frame:SetScript("OnEvent", function(_, event) seen[#seen + 1] = event end)
	end)

	it("starts the player outdoors in Stormwind City", function()
		local y, x, z, instance = UnitPosition("player")
		assert.same({ -8833, 622, 0, 0 }, { y, x, z, instance })
		assert.equals(STORMWIND, C_Map.GetBestMapForUnit("player"))
		assert.equals("Stormwind City", GetZoneText())
		assert.equals("", GetSubZoneText())
		assert.equals("Stormwind City", GetMinimapZoneText())
		assert.is_false(IsIndoors())
		assert.equals(0, GetPlayerFacing())
		local name, instanceType, _, _, _, _, _, instanceID = GetInstanceInfo()
		assert.same({ "Eastern Kingdoms", "none", 0 }, { name, instanceType, instanceID })
		assert.is_nil(UnitPosition("target"))
	end)

	it("puts a position on a real map and back", function()
		State.SetPosition(0, GOLDSHIRE.y, GOLDSHIRE.x)
		-- Westfall's world rect holds Goldshire too: the smaller rect, Elwynn's, wins.
		local onWestfall = C_Map.GetPlayerMapPosition(WESTFALL, "player")
		assert.is_true(onWestfall.x > 0 and onWestfall.x < 1 and onWestfall.y > 0 and onWestfall.y < 1)
		assert.equals(ELWYNN, C_Map.GetBestMapForUnit("player"))
		local position = C_Map.GetPlayerMapPosition(ELWYNN, "player")
		assert.near(GOLDSHIRE_ON_ELWYNN.x, position.x, 1e-4)
		assert.near(GOLDSHIRE_ON_ELWYNN.y, position.y, 1e-4)

		local instance, world = C_Map.GetWorldPosFromMapPos(ELWYNN, position)
		assert.equals(0, instance)
		assert.near(GOLDSHIRE.y, world.x, 1e-6)
		assert.near(GOLDSHIRE.x, world.y, 1e-6)
		local mapID, again = C_Map.GetMapPosFromWorldPos(0, world)
		assert.equals(ELWYNN, mapID)
		assert.near(position.x, again.x, 1e-9)
		assert.near(position.y, again.y, 1e-9)

		-- The same spot on the continent and the world map lies inside Elwynn's rect there.
		for _, top in ipairs({ EASTERN_KINGDOMS, AZEROTH }) do
			local left, right, upper, lower = C_Map.GetMapRectOnMap(ELWYNN, top)
			local onTop = C_Map.GetPlayerMapPosition(top, "player")
			assert.near(left + (right - left) * position.x, onTop.x, 1e-9)
			assert.near(upper + (lower - upper) * position.y, onTop.y, 1e-9)
		end
		-- Elsewhere on the same instance the position runs off the map; another instance has none.
		assert.is_true(C_Map.GetPlayerMapPosition(STORMWIND, "player").y > 1)
		assert.is_nil(C_Map.GetPlayerMapPosition(DUROTAR, "player"))
		assert.is_nil(C_Map.GetPlayerMapPosition(ELWYNN, "party1"))
	end)

	it("answers C_Map from the pinned UiMap table", function()
		assert.same({ mapID = ELWYNN, name = "Elwynn Forest", mapType = Enum.UIMapType.Zone,
			parentMapID = EASTERN_KINGDOMS, flags = 2 }, C_Map.GetMapInfo(ELWYNN))
		assert.is_nil(C_Map.GetMapInfo(999999))
		local continents = {}
		for _, info in ipairs(C_Map.GetMapChildrenInfo(AZEROTH, Enum.UIMapType.Continent)) do
			continents[#continents + 1] = info.mapID
		end
		assert.same({ KALIMDOR, EASTERN_KINGDOMS }, continents)
		local zones = C_Map.GetMapChildrenInfo(AZEROTH, Enum.UIMapType.Zone, true)
		assert.is_true(#zones >= 3)
		assert.same({}, C_Map.GetMapChildrenInfo(AZEROTH, Enum.UIMapType.Zone))
		State.SetPosition(0, GOLDSHIRE.y, GOLDSHIRE.x)
		local onContinent = C_Map.GetPlayerMapPosition(EASTERN_KINGDOMS, "player")
		assert.equals(ELWYNN, C_Map.GetMapInfoAtPosition(EASTERN_KINGDOMS, onContinent:GetXY()).mapID)
		assert.equals(EASTERN_KINGDOMS, C_Map.GetMapInfoAtPosition(AZEROTH, 0.7, 0.5).mapID)
		assert.equals(ELWYNN, C_Map.GetMapInfoAtPosition(ELWYNN, 0.5, 0.5).mapID)
		assert.equals("Elwynn Forest", C_Map.GetAreaInfo(12))
		local width, height = C_Map.GetMapWorldSize(ELWYNN)
		assert.near(3470.83, width, 0.01)
		assert.near(2314.58, height, 0.01)
	end)

	it("fires the zone events when the player changes map or instance", function()
		State.SetPosition(0, GOLDSHIRE.y, GOLDSHIRE.x)
		assert.same({ "ZONE_CHANGED_NEW_AREA" }, Seen())
		assert.equals("Elwynn Forest", GetZoneText())
		State.SetPosition(0, GOLDSHIRE.y + 10, GOLDSHIRE.x)
		assert.same({}, Seen())
		State.SetZone("Elwynn Forest", "Goldshire")
		assert.same({ "ZONE_CHANGED" }, Seen())
		assert.equals("Goldshire", GetMinimapZoneText())
		State.SetZone("Duskwood", "Darkshire")
		assert.same({ "ZONE_CHANGED_NEW_AREA", "ZONE_CHANGED" }, Seen())

		State.SetPosition(1, -600, -4200)
		assert.same({ "PLAYER_ENTERING_WORLD", "ZONE_CHANGED_NEW_AREA" }, Seen())
		assert.equals(DUROTAR, C_Map.GetBestMapForUnit("player"))
		assert.same({ "Durotar", "" }, { GetZoneText(), GetSubZoneText() })
		assert.equals("Kalimdor", (GetInstanceInfo()))
	end)

	it("moves the player along their facing on each Mock.Advance step", function()
		State.SetPosition(0, GOLDSHIRE.y, GOLDSHIRE.x)
		Seen()
		State.SetFacing(-math.pi / 2)
		assert.near(1.5 * math.pi, GetPlayerFacing(), 1e-12)
		assert.same({}, Seen())
		State.SetSpeed(7)
		assert.same({ "PLAYER_STARTED_MOVING" }, Seen())
		assert.is_true(IsPlayerMoving())
		Mock.Advance(10)
		local y, x = UnitPosition("player")
		assert.near(GOLDSHIRE.y, y, 1e-9)
		assert.near(GOLDSHIRE.x - 70, x, 1e-9)

		-- North from Elwynn Forest into Stormwind City.
		State.SetPosition(0, -9300, 600)
		Seen()
		State.SetFacing(0)
		Mock.Advance(60, 1)
		assert.same({ "ZONE_CHANGED_NEW_AREA" }, Seen())
		assert.equals("Stormwind City", GetZoneText())
		State.SetSpeed(0)
		assert.same({ "PLAYER_STOPPED_MOVING" }, Seen())
		assert.is_false(IsPlayerMoving())
	end)

	it("fires the indoor events when the player goes inside", function()
		State.SetIndoors(true)
		assert.same({ "ZONE_CHANGED_INDOORS", "MINIMAP_UPDATE_ZOOM" }, Seen())
		assert.is_true(IsIndoors())
		assert.is_false(IsOutdoors())
		State.SetIndoors(true)
		assert.same({}, Seen())
	end)

	it("starts every map data list empty and fires each setter's event", function()
		assert.same({}, C_TaxiMap.GetAllTaxiNodes(ELWYNN))
		assert.same({}, C_DeathInfo.GetGraveyardsForMap(ELWYNN))
		assert.same({}, C_AreaPoiInfo.GetAreaPOIForMap(ELWYNN))
		assert.same({}, C_VignetteInfo.GetVignettes())
		assert.is_nil(C_MapExplorationInfo.GetExploredAreaIDsAtPosition(ELWYNN, CreateVector2D(0.5, 0.5)))
		assert.same({}, C_MapExplorationInfo.GetExploredMapTextures(ELWYNN))
		assert.same({}, C_QuestLine.GetAvailableQuestLines(ELWYNN))

		State.SetTaxiNodes(ELWYNN, { { nodeID = 2, name = "Stormwind", position = { x = 0.3, y = 0.1 } } })
		local node = C_TaxiMap.GetTaxiNodesForMap(ELWYNN)[1]
		assert.same({ 0.3, 0.1 }, { node.position:GetXY() })
		assert.is_true(C_TaxiMap.ShouldMapShowTaxiNodes(ELWYNN))
		State.SetGraveyards(ELWYNN, { { graveyardID = 1, name = "Goldshire", position = { x = 0.4, y = 0.6 } } })
		assert.equals("Goldshire", C_DeathInfo.GetGraveyardsForMap(ELWYNN)[1].name)
		State.SetAreaPOIs(ELWYNN, { { areaPoiID = 501, name = "Lion's Pride Inn", position = { x = 0.42, y = 0.66 } } })
		assert.same({ 501 }, C_AreaPoiInfo.GetAreaPOIForMap(ELWYNN))
		assert.equals("Lion's Pride Inn", C_AreaPoiInfo.GetAreaPOIInfo(ELWYNN, 501).name)
		assert.equals("Lion's Pride Inn", C_AreaPoiInfo.GetAreaPOIInfo(nil, 501).name)
		State.SetExploration(ELWYNN, { areaIDs = { 87 }, textures = { { fileDataIDs = { 1 } } } })
		assert.same({ 87 }, C_MapExplorationInfo.GetExploredAreaIDsAtPosition(ELWYNN, CreateVector2D(0.5, 0.5)))
		State.SetQuestLines(ELWYNN, { { questLineID = 7, questID = 54, questLineName = "Report", questIDs = { 54, 60 } } })
		assert.equals(7, C_QuestLine.GetQuestLineInfo(54, ELWYNN).questLineID)
		assert.same({ 54, 60 }, C_QuestLine.GetQuestLineQuests(7))
		assert.is_false(C_QuestLine.IsComplete(7))
		State.SetVignettes({ { vignetteGUID = "Vignette-0-1", name = "Mother Fang", uiMapID = ELWYNN,
			position = { x = 0.38, y = 0.79 } } })
		assert.same({ "Vignette-0-1" }, C_VignetteInfo.GetVignettes())
		assert.same({ vignetteGUID = "Vignette-0-1", name = "Mother Fang" }, C_VignetteInfo.GetVignetteInfo("Vignette-0-1"))
		local onElwynn = C_VignetteInfo.GetVignettePosition("Vignette-0-1", ELWYNN)
		assert.near(0.38, onElwynn.x, 1e-9)
		assert.near(0.79, onElwynn.y, 1e-9)
		local left, right = C_Map.GetMapRectOnMap(ELWYNN, EASTERN_KINGDOMS)
		assert.near(left + (right - left) * 0.38, C_VignetteInfo.GetVignettePosition("Vignette-0-1", EASTERN_KINGDOMS).x, 1e-9)
		assert.is_nil(C_VignetteInfo.GetVignettePosition("Vignette-0-1", DUROTAR))

		assert.same({ "TAXI_NODE_STATUS_CHANGED", "REQUEST_CEMETERY_LIST_RESPONSE", "AREA_POIS_UPDATED",
			"MAP_EXPLORATION_UPDATED", "QUESTLINE_UPDATE", "VIGNETTES_UPDATED" }, Seen())
	end)
end)

describe("wowmock movement, waypoint, clock and character state", function()
	local seen

	local function Seen()
		local events = seen
		seen = {}
		return events
	end

	before_each(function()
		Mock.Install()
		seen = {}
		local frame = CreateFrame("Frame")
		for _, event in ipairs({ "PLAYER_CONTROL_LOST", "PLAYER_CONTROL_GAINED", "USER_WAYPOINT_UPDATED",
			"SUPER_TRACKING_CHANGED", "SKILL_LINES_CHANGED", "CRITERIA_UPDATE" }) do
			frame:RegisterEvent(event)
		end
		frame:SetScript("OnEvent", function(_, event) seen[#seen + 1] = event end)
	end)

	it("moves on the ground at the client's base speeds by default", function()
		assert.same({ 0, 7, 7, 4.722222 }, { GetUnitSpeed("player") })
		assert.is_false(IsFlying())
		assert.is_false(IsFalling("player"))
		assert.is_false(IsSwimming())
		assert.is_false(UnitOnTaxi("player"))
		State.SetSpeed(7)
		assert.equals(7, (GetUnitSpeed("player")))
		assert.same({ 0, 7, 7, 4.722222 }, { GetUnitSpeed("target") })
	end)

	it("sets flying, swimming, falling and taxi flights", function()
		State.SetMovement({ flying = true, flightSpeed = 21 })
		assert.is_true(IsFlying())
		assert.is_true(IsFlying("player"))
		assert.is_false(IsFlying("target"))
		assert.equals(21, select(3, GetUnitSpeed("player")))
		State.SetMovement({ flying = false, swimming = true, falling = true })
		assert.same({ false, true, true }, { IsFlying(), IsSwimming(), IsFalling() })
		assert.same({}, Seen())
		State.SetMovement({ taxi = true })
		assert.is_true(UnitOnTaxi("player"))
		assert.same({ "PLAYER_CONTROL_LOST" }, Seen())
		State.SetMovement({ taxi = false })
		assert.same({ "PLAYER_CONTROL_GAINED" }, Seen())
		assert.is_false(State.GetWorld().taxi)
		assert.has_error(function() State.SetMovement({ mounted = true }) end)
	end)

	it("returns secret speeds under unit restrictions", function()
		Mock.InstallUI()
		assert.is_true(Mock.IsSecret((GetUnitSpeed("player"))))
	end)

	it("keeps one user waypoint and fires its updates", function()
		assert.is_false(C_Map.CanSetUserWaypointOnMap(AZEROTH))
		assert.is_true(C_Map.CanSetUserWaypointOnMap(ELWYNN))
		assert.is_false(C_Map.CanSetUserWaypointOnMap(-1))
		assert.is_false(C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(AZEROTH, 0.5, 0.5)))
		assert.is_false(C_Map.HasUserWaypoint())
		assert.is_nil(C_Map.GetUserWaypoint())
		assert.same({}, Seen())

		local point = UiMapPoint.CreateFromCoordinates(ELWYNN, GOLDSHIRE_ON_ELWYNN.x, GOLDSHIRE_ON_ELWYNN.y)
		assert.is_true(C_Map.SetUserWaypoint(point))
		assert.same({ "USER_WAYPOINT_UPDATED" }, Seen())
		point.position.x = 0
		local stored = C_Map.GetUserWaypoint()
		assert.equals(ELWYNN, stored.uiMapID)
		assert.near(GOLDSHIRE_ON_ELWYNN.x, stored.position.x, 1e-9)
		assert.is_true(stored ~= C_Map.GetUserWaypoint())
		-- Goldshire on the continent's map, where the player standing there is.
		State.SetPosition(0, GOLDSHIRE.y, GOLDSHIRE.x)
		local onContinent = C_Map.GetUserWaypointPositionForMap(EASTERN_KINGDOMS)
		local player = C_Map.GetPlayerMapPosition(EASTERN_KINGDOMS, "player")
		assert.near(player.x, onContinent.x, 1e-3)
		assert.near(player.y, onContinent.y, 1e-3)
		assert.is_nil(C_Map.GetUserWaypointPositionForMap(KALIMDOR))

		C_SuperTrack.SetSuperTrackedUserWaypoint(true)
		Seen()
		C_Map.ClearUserWaypoint()
		assert.same({ "SUPER_TRACKING_CHANGED", "USER_WAYPOINT_UPDATED" }, Seen())
		assert.is_false(C_Map.HasUserWaypoint())
		C_Map.ClearUserWaypoint()
		assert.same({}, Seen())
	end)

	it("answers map level ranges and dungeon entrances", function()
		assert.same({ 0, 0, 0, 0 }, { C_Map.GetMapLevels(ELWYNN) })
		State.SetMapLevels(ELWYNN, 1, 10)
		assert.same({ 1, 10 }, { C_Map.GetMapLevels(ELWYNN) })
		State.SetDungeonEntrances(WESTFALL, { { journalInstanceID = 63, name = "Deadmines", areaPoiID = 1,
			description = "A dungeon", position = { x = 0.42, y = 0.72 }, atlasName = "Dungeon" } })
		local entrances = C_EncounterJournal.GetDungeonEntrancesForMap(WESTFALL)
		assert.equals("Deadmines", entrances[1].name)
		assert.near(0.42, entrances[1].position.x, 1e-9)
		assert.is_true(entrances[1] ~= C_EncounterJournal.GetDungeonEntrancesForMap(WESTFALL)[1])
		assert.same({}, C_EncounterJournal.GetDungeonEntrancesForMap(ELWYNN))
	end)

	it("runs the game clock from the time a scenario sets", function()
		State.SetGameTime(5, 59)
		assert.same({ 5, 59 }, { GetGameTime() })
		assert.is_false(C_DateAndTime.IsDayTime())
		Mock.Advance(60)
		assert.same({ 6, 0 }, { GetGameTime() })
		assert.is_true(C_DateAndTime.IsDayTime())
		State.SetGameTime(23, 59)
		Mock.Advance(120)
		assert.same({ 0, 1 }, { GetGameTime() })
	end)

	it("lists professions in GetProfessions' slots", function()
		assert.same({}, { GetProfessions() })
		State.SetProfessions({
			{ name = "Cooking", kind = "cooking", rank = 75, maxRank = 150, skillLine = 185 },
			{ name = "Herbalism", rank = 120, maxRank = 150, skillLine = 182, rankModifier = 15 },
			{ name = "Mining", rank = 1, maxRank = 75, skillLine = 186 },
			{ name = "Fishing", kind = "fishing", rank = 10, maxRank = 75, skillLine = 356 },
		})
		assert.same({ "SKILL_LINES_CHANGED" }, Seen())
		local prof1, prof2, archaeology, fishing, cooking = GetProfessions()
		assert.same({ 2, 3, nil, 4, 1 }, { prof1, prof2, archaeology, fishing, cooking })
		local name, icon, rank, maxRank, _, _, skillLine, modifier = GetProfessionInfo(2)
		assert.same({ "Herbalism", 136246, 120, 150, 182, 15 }, { name, icon, rank, maxRank, skillLine, modifier })
		assert.is_nil(GetProfessionInfo(9))
		assert.has_error(function() State.SetProfessions({ { name = "X", kind = "alchemy" } }) end)
	end)

	it("answers achievement criteria", function()
		assert.equals(0, GetAchievementNumCriteria(6))
		State.SetAchievementCriteria(6, { { criteriaString = "Reach level 10", quantity = 7, reqQuantity = 10, criteriaID = 1 } })
		assert.same({ "CRITERIA_UPDATE" }, Seen())
		assert.equals(1, GetAchievementNumCriteria(6))
		local text, _, completed, quantity, required, _, _, _, quantityString, criteriaID = GetAchievementCriteriaInfo(6, 1)
		assert.same({ "Reach level 10", false, 7, 10, "7", 1 }, { text, completed, quantity, required, quantityString, criteriaID })
		assert.is_nil(GetAchievementCriteriaInfo(6, 2))
	end)

	it("counts the player's subgroup members", function()
		assert.equals(0, GetNumSubgroupMembers())
		State.Preset("party")
		assert.equals(4, GetNumSubgroupMembers())
		State.Preset("raid")
		assert.equals(4, GetNumSubgroupMembers())
		State.SetGroup({ raid = true, members = { { name = "A", subgroup = 1 }, { name = "B", subgroup = 2 } } })
		assert.equals(1, GetNumSubgroupMembers())
	end)
end)

describe("wowmock unit positions", function()
	before_each(function()
		Mock.Install()
		State.SetPosition(0, GOLDSHIRE.y, GOLDSHIRE.x)
	end)

	it("answers group members' positions from SetGroup, SetUnit and SetUnitPosition", function()
		State.SetGroup({ members = { { name = "Near", y = GOLDSHIRE.y + 10, x = GOLDSHIRE.x }, { name = "Lost" } } })
		assert.same({ GOLDSHIRE.y + 10, GOLDSHIRE.x, 0, 0 }, { UnitPosition("party1") })
		assert.is_nil(UnitPosition("party2"))
		local onElwynn = C_Map.GetPlayerMapPosition(ELWYNN, "party1")
		local player = C_Map.GetPlayerMapPosition(ELWYNN, "player")
		assert.near(player.x, onElwynn.x, 1e-6)
		assert.is_true(onElwynn.y < player.y)
		State.SetUnit("party2", { y = GOLDSHIRE.y, x = GOLDSHIRE.x + 5 })
		assert.same({ GOLDSHIRE.y, GOLDSHIRE.x + 5, 0, 0 }, { UnitPosition("party2") })
		State.SetUnitPosition("party2", 1, 100, 200)
		assert.same({ 100, 200, 0, 1 }, { UnitPosition("party2") })
		assert.is_nil(C_Map.GetPlayerMapPosition(ELWYNN, "party2"))
		State.SetUnitPosition("party2", nil)
		assert.is_nil(UnitPosition("party2"))
	end)
end)
