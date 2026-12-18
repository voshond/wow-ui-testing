--[[
World and map state for scenarios: where the player is, which way they face,
how fast they move, indoors or not, the zone texts, and the map data the
world map and minimap ask for (taxi nodes, graveyards, area POIs, vignettes,
exploration, quest lines, dungeon entrances, level ranges), the user waypoint,
the player's movement, the game clock, professions and achievement criteria.
The setters extend wowmock/state.lua's State (Mock.State) and fire the events
the client fires for each change.

	local State = require("wowmock.state")
	State.SetPosition(0, -9464, 62)     -- Goldshire, Elwynn Forest: ZONE_CHANGED_NEW_AREA
	State.SetFacing(math.pi / 2)        -- west
	State.SetSpeed(7)                   -- PLAYER_STARTED_MOVING; Mock.Advance moves the player
	State.SetZone("Elwynn Forest", "Goldshire")
	State.SetMovement({ swimming = true })
	State.SetGameTime(21, 30)           -- night: C_DateAndTime.IsDayTime() is false

Positions are world coordinates as UnitPosition returns them: an instance (the
client's MapID, 0 for the Eastern Kingdoms), y (north) and x (west), in
yards. Facing is GetPlayerFacing's: radians counter-clockwise from north.

The C_Map functions answer from the pinned UiMap, UiMapAssignment and
AreaTable exports (ClientData.Maps, clientdata/maps/): a map knows only the
world rect its assignment gives. The best map for a position is the smallest
zone, dungeon or orphan map (micro maps too, indoors) whose rect holds it,
else its continent; the client decides by area instead, so where two zone
rects overlap the mock may pick the other one.

Mock.Install puts the player in Stormwind City (Trade District), outdoors and
standing on the ground; every map data list starts empty, as for a client
without them. There is no user waypoint, no profession and no achievement
criteria, and the game clock follows the server clock (UTC).
]]
local ClientData = require("wowmock.clientdata")
local State = require("wowmock.state")

local World = {}

local TAU = 2 * math.pi
-- The client's base speeds in yards per second: running, flying, swimming.
local RUN_SPEED, FLIGHT_SPEED, SWIM_SPEED = 7, 7, 4.722222
local Mock -- the mock this state is installed into (World.Install)
-- { instance, y, x, facing, speed, indoors, mapID, flying, swimming, falling, taxi,
-- runSpeed, flightSpeed, swimSpeed }
local player
local mapData -- per-map lists the setters fill: { [kind] = { [uiMapID] = list } }
local vignettes
local waypoint -- the user waypoint: { uiMapID, position = { x, y }, z }, or nil
local mapLevels -- uiMapID -> { playerMin, playerMax, petMin, petMax }
local clock -- the game clock State.SetGameTime set: { minutes, at = Mock.time }, or nil
local professions -- profession records, in GetProfessions' order
local criteria -- achievementID -> criteria records

local function Fire(event, ...)
	assert(Mock.API.Snapshot().events[event], event .. " is not a client event")
	Mock.FireEvent(event, ...)
end

local function Copy(value)
	if type(value) ~= "table" then return value end
	local copy = {}
	for key, field in pairs(value) do copy[key] = Copy(field) end
	return copy
end

-- A scenario's position ({ x, y } or a Vector2D) as the client's Vector2D.
local function Vector(position)
	return position and CreateVector2D(position.x, position.y)
end

-- A copy of a scenario record with its `position` as a Vector2D.
local function Out(record)
	local copy = Copy(record)
	if copy.position then copy.position = Vector(copy.position) end
	return copy
end

-- Map geometry -------------------------------------------------------------------

-- An assignment row's fields (clientdata/maps/ describes them).
local function Rect(row)
	return {
		uiMapID = row[1], order = row[2], instance = row[3], areaID = row[4],
		uiMinX = row[5], uiMinY = row[6], uiMaxX = row[7], uiMaxY = row[8],
		minY = row[9], minX = row[10], maxY = row[11], maxX = row[12],
	}
end

local function Assignments()
	local list = {}
	for id, row in pairs(ClientData.Maps().assignments) do
		local rect = Rect(row)
		rect.id = id
		list[#list + 1] = rect
	end
	table.sort(list, function(a, b) return a.id < b.id end)
	return list
end

local function MapRow(uiMapID)
	return type(uiMapID) == "number" and ClientData.Maps().maps[uiMapID] or nil
end

local function Contains(rect, y, x)
	return y >= rect.minY and y <= rect.maxY and x >= rect.minX and x <= rect.maxX
end

local function WorldArea(rect)
	return (rect.maxY - rect.minY) * (rect.maxX - rect.minX)
end

-- The map position of world (y, x) through `rect`: west runs right to left
-- and north bottom to top, as on the client's maps.
local function ToMap(rect, y, x)
	local fx = (rect.maxX - x) / (rect.maxX - rect.minX)
	local fy = (rect.maxY - y) / (rect.maxY - rect.minY)
	return rect.uiMinX + fx * (rect.uiMaxX - rect.uiMinX), rect.uiMinY + fy * (rect.uiMaxY - rect.uiMinY)
end

local function ToWorld(rect, mapX, mapY)
	local fx = (mapX - rect.uiMinX) / (rect.uiMaxX - rect.uiMinX)
	local fy = (mapY - rect.uiMinY) / (rect.uiMaxY - rect.uiMinY)
	return rect.maxY - fy * (rect.maxY - rect.minY), rect.maxX - fx * (rect.maxX - rect.minX)
end

-- The map's assignment on `instance` (its first, when nil).
local function RectOn(uiMapID, instance)
	for _, rect in ipairs(Assignments()) do
		if rect.uiMapID == uiMapID and (instance == nil or rect.instance == instance) then return rect end
	end
end

-- The map's assignment whose map rect holds (mapX, mapY), else its first.
local function RectAt(uiMapID, mapX, mapY)
	local first
	for _, rect in ipairs(Assignments()) do
		if rect.uiMapID == uiMapID then
			first = first or rect
			if mapX >= rect.uiMinX and mapX <= rect.uiMaxX and mapY >= rect.uiMinY and mapY <= rect.uiMaxY then
				return rect
			end
		end
	end
	return first
end

-- A map position on `fromMapID` as a position on `toMapID` (a Vector2D), or
-- nil when the two maps do not share an instance.
local function Translate(fromMapID, position, toMapID)
	local from = RectAt(fromMapID, position.x, position.y)
	local to = from and RectOn(toMapID, from.instance)
	if to then return CreateVector2D(ToMap(to, ToWorld(from, position.x, position.y))) end
end

-- The smallest world map (System 0) on `instance` holding (y, x) whose type
-- `accept` takes, and its assignment.
local function Smallest(instance, y, x, accept)
	local best
	for _, rect in ipairs(Assignments()) do
		local map = MapRow(rect.uiMapID)
		if map and map[5] == 0 and rect.instance == instance and Contains(rect, y, x) and accept(map[3], rect.uiMapID)
			and (not best or WorldArea(rect) < WorldArea(best)) then
			best = rect
		end
	end
	return best
end

local function BestRect(instance, y, x, indoors)
	local T = Enum.UIMapType
	local zones = { [T.Zone] = true, [T.Dungeon] = true, [T.Orphan] = true, [T.Micro] = indoors or nil }
	return Smallest(instance, y, x, function(mapType) return zones[mapType] end)
		or Smallest(instance, y, x, function(mapType) return mapType == T.Continent end)
		or Smallest(instance, y, x, function() return true end)
end

local function MapInfo(uiMapID)
	local map = MapRow(uiMapID)
	if not map then return nil end
	return { mapID = uiMapID, name = map[1], mapType = map[3], parentMapID = map[2], flags = map[4] }
end

local function IsDescendant(uiMapID, ancestor)
	local map = MapRow(uiMapID)
	while map and map[2] ~= 0 do
		if map[2] == ancestor then return true end
		map = MapRow(map[2])
	end
	return false
end

-- The zone text of an assignment: its area's name, else its map's.
local function ZoneName(rect)
	local area = ClientData.Maps().areas[rect.areaID]
	return area and area[1] or MapRow(rect.uiMapID)[1]
end

-- Player state -------------------------------------------------------------------

-- Finds the player's best map; a new one (or a new instance) sets the zone
-- texts from it and fires the client's zone events.
local function Locate(newInstance)
	local rect = BestRect(player.instance, player.y, player.x, player.indoors)
	local mapID = rect and rect.uiMapID
	if mapID == player.mapID and not newInstance then return end
	player.mapID = mapID
	if newInstance then Fire("PLAYER_ENTERING_WORLD", false, false) end
	if rect then Mock.zone, Mock.subZone = ZoneName(rect), "" end
	Fire("ZONE_CHANGED_NEW_AREA")
end

function State.SetPosition(instance, y, x)
	assert(type(instance) == "number" and type(y) == "number" and type(x) == "number",
		"State.SetPosition(instance, y, x)")
	local newInstance = instance ~= player.instance
	player.instance, player.y, player.x = instance, y, x
	Locate(newInstance)
end

-- Facing changes fire nothing in the client.
function State.SetFacing(radians)
	assert(type(radians) == "number", "State.SetFacing(radians)")
	player.facing = radians % TAU
end

-- Yards per second along the facing; Mock.Advance moves the player each step.
function State.SetSpeed(speed)
	assert(type(speed) == "number" and speed >= 0, "State.SetSpeed(yardsPerSecond)")
	local wasMoving = player.speed > 0
	player.speed = speed
	if speed > 0 and not wasMoving then Fire("PLAYER_STARTED_MOVING")
	elseif speed == 0 and wasMoving then Fire("PLAYER_STOPPED_MOVING") end
end

function State.SetIndoors(indoors)
	indoors = indoors == true
	if indoors == player.indoors then return end
	player.indoors = indoors
	Fire("ZONE_CHANGED_INDOORS")
	Fire("MINIMAP_UPDATE_ZOOM")
	Locate(false)
end

-- The zone texts: a new zone fires ZONE_CHANGED_NEW_AREA, a new subzone
-- ZONE_CHANGED. Moving onto another map sets them from that map again.
function State.SetZone(zone, subzone)
	assert(type(zone) == "string" and (subzone == nil or type(subzone) == "string"), "State.SetZone(zone[, subzone])")
	subzone = subzone or ""
	local newZone, newSubzone = zone ~= Mock.zone, subzone ~= Mock.subZone
	Mock.zone, Mock.subZone = zone, subzone
	if newZone then Fire("ZONE_CHANGED_NEW_AREA") end
	if newSubzone then Fire("ZONE_CHANGED") end
end

local MOVEMENT_FIELDS = { flying = true, swimming = true, falling = true, taxi = true, runSpeed = true,
	flightSpeed = true, swimSpeed = true }

--[[
Sets how the player moves: { flying, swimming, falling, taxi } (booleans) and
the base speeds GetUnitSpeed returns (runSpeed, flightSpeed, swimSpeed). A
taxi flight starting fires PLAYER_CONTROL_LOST, its end PLAYER_CONTROL_GAINED;
the other fields fire nothing. Move the player with SetSpeed.
]]
function State.SetMovement(fields)
	assert(type(fields) == "table", "State.SetMovement(fields)")
	for key in pairs(fields) do assert(MOVEMENT_FIELDS[key], "SetMovement: unknown field " .. tostring(key)) end
	local wasOnTaxi = player.taxi
	for key, value in pairs(fields) do player[key] = value end
	if player.taxi and not wasOnTaxi then Fire("PLAYER_CONTROL_LOST")
	elseif wasOnTaxi and not player.taxi then Fire("PLAYER_CONTROL_GAINED") end
end

--[[
Puts another unit ("party1", "raid5", "target") at a world position, for
UnitPosition and C_Map.GetPlayerMapPosition. A State.SetGroup member's `y`,
`x` and `instance` fields do the same. Fires nothing: the client sends no
event when a unit moves. nil for y clears it.
]]
function State.SetUnitPosition(unit, instance, y, x)
	local record = assert(State.Get(unit), "no unit behind " .. tostring(unit))
	assert(y == nil or (type(instance) == "number" and type(y) == "number" and type(x) == "number"),
		"State.SetUnitPosition(unit, instance, y, x)")
	record.instance, record.y, record.x = instance, y, x
end

-- The player's position, facing, speed, movement and best map, for specs.
function State.GetWorld()
	return Copy(player)
end

-- Moves the player `elapsed` seconds along their facing (Mock.Advance's step).
function World.Step(elapsed)
	if not player or player.speed == 0 then return end
	local distance = player.speed * elapsed
	player.y = player.y + math.cos(player.facing) * distance
	player.x = player.x + math.sin(player.facing) * distance
	Locate(false)
end

-- Map data -----------------------------------------------------------------------

local function SetMapList(kind, uiMapID, list, event, ...)
	assert(type(uiMapID) == "number" and type(list) == "table", "State.Set" .. kind .. "(uiMapID, list)")
	mapData[kind][uiMapID] = Copy(list)
	if event then Fire(event, ...) end
end

local function MapList(kind, uiMapID)
	local list = {}
	for i, record in ipairs(mapData[kind][uiMapID] or {}) do list[i] = Out(record) end
	return list
end

-- Records of `kind` on `uiMapID` (every map when nil) whose `key` is `value`.
local function FindOnMap(kind, uiMapID, key, value)
	for mapID, list in pairs(mapData[kind]) do
		if uiMapID == nil or mapID == uiMapID then
			for _, record in ipairs(list) do
				if record[key] == value then return record end
			end
		end
	end
end

-- TaxiNodeInfo records ({ nodeID, name, position = { x, y }, atlasName, ... }).
function State.SetTaxiNodes(uiMapID, nodes) SetMapList("TaxiNodes", uiMapID, nodes, "TAXI_NODE_STATUS_CHANGED") end
-- GraveyardMapInfo records ({ graveyardID, name, position, ... }).
function State.SetGraveyards(uiMapID, graveyards)
	SetMapList("Graveyards", uiMapID, graveyards, "REQUEST_CEMETERY_LIST_RESPONSE", false)
end
-- AreaPOIInfo records ({ areaPoiID, name, description, position, atlasName, ... }).
function State.SetAreaPOIs(uiMapID, pois) SetMapList("AreaPOIs", uiMapID, pois, "AREA_POIS_UPDATED") end
-- QuestLineInfo records ({ questLineID, questID, questLineName, x, y, ... }),
-- each with the line's `questIDs` and `isComplete` for the C_QuestLine readers.
function State.SetQuestLines(uiMapID, questLines) SetMapList("QuestLines", uiMapID, questLines, "QUESTLINE_UPDATE", false) end

-- DungeonEntranceMapInfo records ({ areaPoiID, journalInstanceID, name,
-- description, position, atlasName }). The client fires no event for them.
function State.SetDungeonEntrances(uiMapID, entrances) SetMapList("DungeonEntrances", uiMapID, entrances) end

-- A map's level range, as C_Map.GetMapLevels returns it (0s for a map
-- without one). The pinned map table has no level ranges. Fires nothing.
function State.SetMapLevels(uiMapID, playerMin, playerMax, petMin, petMax)
	assert(type(uiMapID) == "number" and type(playerMin) == "number" and type(playerMax) == "number",
		"State.SetMapLevels(uiMapID, playerMin, playerMax[, petMin, petMax])")
	mapLevels[uiMapID] = { playerMin, playerMax, petMin, petMax }
end

-- The explored areas and overlay textures (UiMapExplorationInfo) of a map:
-- { areaIDs = { ... }, textures = { ... } }. The areas answer anywhere on the
-- map: the mock has no area shapes.
function State.SetExploration(uiMapID, exploration)
	assert(type(uiMapID) == "number" and type(exploration) == "table", "State.SetExploration(uiMapID, exploration)")
	mapData.Exploration[uiMapID] = Copy(exploration)
	Fire("MAP_EXPLORATION_UPDATED")
end

-- VignetteInfo records, each with the `uiMapID` and map `position` it is at;
-- C_VignetteInfo.GetVignettePosition gives it on any map of that instance.
function State.SetVignettes(list)
	assert(type(list) == "table", "State.SetVignettes(vignettes)")
	vignettes = Copy(list)
	Fire("VIGNETTES_UPDATED")
end

-- The game clock -----------------------------------------------------------------

-- Sets the server's game time (GetGameTime); it runs on with Mock.Advance.
-- Fires nothing, as the client's clock does.
function State.SetGameTime(hour, minute)
	assert(type(hour) == "number" and type(minute) == "number", "State.SetGameTime(hour, minute)")
	clock = { minutes = hour * 60 + minute, at = Mock.time }
end

local function GameTime()
	if not clock then
		local date = os.date("!*t", GetServerTime())
		return date.hour, date.min
	end
	local minutes = math.floor(clock.minutes + (Mock.time - clock.at) / 60) % (24 * 60)
	return math.floor(minutes / 60), minutes % 60
end

-- Professions and achievements ------------------------------------------------------

local PROFESSION_KINDS = { archaeology = 3, fishing = 4, cooking = 5 }

--[[
Sets the player's professions: { name, icon, rank, maxRank, skillLine,
rankModifier, kind }, each a primary profession unless `kind` is
"archaeology", "fishing" or "cooking". GetProfessions returns the indices of
the first two primary ones, then those three; GetProfessionInfo(index) the
record's values. Fires SKILL_LINES_CHANGED.
]]
function State.SetProfessions(list)
	assert(type(list) == "table", "State.SetProfessions(professions)")
	for _, profession in ipairs(list) do
		assert(profession.kind == nil or PROFESSION_KINDS[profession.kind], "SetProfessions: unknown kind "
			.. tostring(profession.kind))
	end
	professions = Copy(list)
	Fire("SKILL_LINES_CHANGED")
end

local function ProfessionIndices()
	local slots = {}
	local primary = 0
	for index, profession in ipairs(professions) do
		local slot = PROFESSION_KINDS[profession.kind]
		if not slot and primary < 2 then
			primary = primary + 1
			slot = primary
		end
		if slot and not slots[slot] then slots[slot] = index end
	end
	return slots[1], slots[2], slots[3], slots[4], slots[5]
end

--[[
Sets an achievement's criteria: { criteriaString, criteriaType, completed,
quantity, reqQuantity, charName, flags, assetID, quantityString, criteriaID,
eligible, duration, elapsed }, in order, for GetAchievementNumCriteria and
GetAchievementCriteriaInfo. Fires CRITERIA_UPDATE.
]]
function State.SetAchievementCriteria(achievementID, list)
	assert(type(achievementID) == "number" and type(list) == "table",
		"State.SetAchievementCriteria(achievementID, criteria)")
	criteria[achievementID] = Copy(list)
	Fire("CRITERIA_UPDATE")
end

-- Readers ------------------------------------------------------------------------

local function IsPlayer(unit)
	return type(unit) == "string" and unit:lower() == "player"
end

-- The world position of a unit: the player's, else the one its record has.
local function PositionOf(unit)
	if IsPlayer(unit) then return player.instance, player.y, player.x end
	local record = State.Get(unit)
	if record and type(record.y) == "number" and type(record.x) == "number" then
		return record.instance or player.instance, record.y, record.x
	end
end

local function InstallReaders()
	_G.UnitPosition = function(unit)
		local instance, y, x = PositionOf(unit)
		if instance then return y, x, 0, instance end
	end
	_G.GetPlayerFacing = function() return player.facing end
	_G.IsPlayerMoving = function() return player.speed > 0 end
	-- The player's speeds; other units stand at the client's base speeds.
	_G.GetUnitSpeed = function(unit)
		if IsPlayer(unit) then
			return State.HideAll(player.speed, player.runSpeed, player.flightSpeed, player.swimSpeed)
		end
		return State.HideAll(0, RUN_SPEED, FLIGHT_SPEED, SWIM_SPEED)
	end
	-- Only the player moves: other units are on the ground.
	local function Moving(key)
		return function(unit) return (unit == nil or IsPlayer(unit)) and player[key] == true end
	end
	_G.IsFlying, _G.IsFalling, _G.IsSwimming = Moving("flying"), Moving("falling"), Moving("swimming")
	_G.UnitOnTaxi = function(unit) return IsPlayer(unit) and player.taxi == true end
	_G.GetGameTime = GameTime
	-- Day runs from 06:00 to 18:00 game time.
	C_DateAndTime.IsDayTime = function()
		local hour = GameTime()
		return hour >= 6 and hour < 18
	end
	_G.GetProfessions = ProfessionIndices
	_G.GetProfessionInfo = function(index)
		local p = professions[index]
		if p then
			return p.name, p.icon or 136246, p.rank or 0, p.maxRank or 0, p.numSpells or 0, p.spellOffset or 0,
				p.skillLine, p.rankModifier or 0, p.specializationIndex or 0, p.specializationOffset or 0, p.name
		end
	end
	_G.GetAchievementNumCriteria = function(achievementID) return #(criteria[achievementID] or {}) end
	_G.GetAchievementCriteriaInfo = function(achievementID, index)
		local c = (criteria[achievementID] or {})[index]
		if c then
			local quantity, reqQuantity = c.quantity or 0, c.reqQuantity or 0
			return c.criteriaString or "", c.criteriaType or 0, c.completed == true, quantity, reqQuantity,
				c.charName or "", c.flags or 0, c.assetID or 0, c.quantityString or tostring(quantity), c.criteriaID or 0,
				c.eligible ~= false, c.duration, c.elapsed
		end
	end
	_G.IsIndoors = function() return player.indoors end
	_G.IsOutdoors = function() return not player.indoors end
	-- The open world: the instance's continent by name, no difficulty.
	_G.GetInstanceInfo = function()
		local rect = Smallest(player.instance, player.y, player.x,
			function(mapType) return mapType == Enum.UIMapType.Continent end) or RectOn(player.mapID)
		local name = rect and MapRow(rect.uiMapID)[1] or ""
		return name, "none", 0, "", 0, 0, false, player.instance, 0, nil
	end
	_G.GetZoneText = function() return Mock.zone end
	_G.GetRealZoneText = function() return Mock.zone end
	_G.GetSubZoneText = function() return Mock.subZone end
	_G.GetMinimapZoneText = function() return Mock.subZone ~= "" and Mock.subZone or Mock.zone end
	-- No zone has a PvP type and no battleground runs: the mock has no PvP data.
	_G.C_PvP = {
		GetZonePVPInfo = function() return nil, false, nil end,
		GetOutdoorPvPWaitTime = function() return nil end,
		GetBattlefieldFlagPosition = function() return nil end,
		GetBattlefieldVehicles = function() return {} end,
		IsWarModeDesired = function() return false end,
		GetWarModeRewardBonus = function() return 0 end,
	}

	_G.C_Map = {
		GetMapInfo = MapInfo,
		GetAreaInfo = function(areaID)
			local area = ClientData.Maps().areas[areaID]
			return area and area[1]
		end,
		GetFallbackWorldMapID = function() return 947 end,
		GetMapChildrenInfo = function(uiMapID, mapType, allDescendants)
			local children = {}
			for id, map in pairs(ClientData.Maps().maps) do
				local isChild = map[2] == uiMapID or (allDescendants and IsDescendant(id, uiMapID))
				if isChild and (mapType == nil or map[3] == mapType) then children[#children + 1] = MapInfo(id) end
			end
			table.sort(children, function(a, b) return a.mapID < b.mapID end)
			return children
		end,
		-- The map's rect on an ancestor's map (minX, maxX, minY, maxY in 0..1).
		GetMapRectOnMap = function(uiMapID, topUiMapID)
			local rect = RectOn(uiMapID)
			local top = rect and RectOn(topUiMapID, rect.instance)
			if not top then return 0, 0, 0, 0 end
			local left, upper = ToMap(top, rect.maxY, rect.maxX)
			local right, lower = ToMap(top, rect.minY, rect.minX)
			return left, right, upper, lower
		end,
		GetMapWorldSize = function(uiMapID)
			local rect = RectOn(uiMapID)
			if not rect then return 0, 0 end
			return rect.maxX - rect.minX, rect.maxY - rect.minY
		end,
		GetBestMapForUnit = function(unit)
			if IsPlayer(unit) then return player.mapID end
		end,
		GetPlayerMapPosition = function(uiMapID, unit)
			local instance, y, x = PositionOf(unit)
			local rect = instance and RectOn(uiMapID, instance)
			if rect then return CreateVector2D(ToMap(rect, y, x)) end
		end,
		GetWorldPosFromMapPos = function(uiMapID, mapPosition)
			local rect = RectAt(uiMapID, mapPosition.x, mapPosition.y)
			if not rect then return nil end
			local y, x = ToWorld(rect, mapPosition.x, mapPosition.y)
			return rect.instance, CreateVector2D(y, x)
		end,
		GetMapPosFromWorldPos = function(instance, worldPosition, overrideUiMapID)
			local y, x = worldPosition.x, worldPosition.y
			local rect = overrideUiMapID and RectOn(overrideUiMapID, instance) or BestRect(instance, y, x, false)
			if not rect then return nil end
			return rect.uiMapID, CreateVector2D(ToMap(rect, y, x))
		end,
		-- Map art (Blizzard's map canvas): one layer of the client's 1002 by 668 map size, its
		-- tiles without textures, as the mock has no map art files.
		MapHasArt = function(uiMapID) return MapRow(uiMapID) ~= nil end,
		GetMapArtID = function(uiMapID) return MapRow(uiMapID) and uiMapID or 0 end,
		GetMapArtLayers = function(uiMapID)
			if not MapRow(uiMapID) then return {} end
			return { { layerWidth = 1002, layerHeight = 668, tileWidth = 256, tileHeight = 256, minScale = 1,
				maxScale = 1, additionalZoomSteps = 0 } }
		end,
		GetMapArtLayerTextures = function() return {} end,
		GetMapArtBackgroundAtlas = function() return nil end,
		GetMapArtHelpTextPosition = function() return nil end,
		GetMapGroupID = function() return nil end,
		GetMapBannersForMap = function() return {} end,
		GetMapLinksForMap = function() return {} end,
		GetMapHighlightInfoAtPosition = function() return nil end,
		GetMapHighlightPulseInfo = function() return nil end,
		GetMapArtZoneTextPosition = function() return nil end,
		GetMapDisplayInfo = function() return false end,
		GetMapGroupMembersInfo = function() return nil end,
		GetBountySetMaps = function() return {} end,
		IsCityMap = function() return false end,
		IsMapValidForNavBarDropdown = function(uiMapID) return MapRow(uiMapID) ~= nil end,
		RequestPreloadMap = function() end,
		CloseWorldMapInteraction = function() end,
		GetMapLevels = function(uiMapID)
			local levels = mapLevels[uiMapID]
			if not levels then return 0, 0, 0, 0 end
			return levels[1], levels[2], levels[3], levels[4]
		end,
		-- Any map but the cosmic and world maps takes a waypoint.
		CanSetUserWaypointOnMap = function(uiMapID)
			local map = MapRow(uiMapID)
			return map ~= nil and map[3] ~= Enum.UIMapType.Cosmic and map[3] ~= Enum.UIMapType.World
		end,
		-- USER_WAYPOINT_UPDATED when it was set.
		SetUserWaypoint = function(point)
			if not C_Map.CanSetUserWaypointOnMap(point.uiMapID) then return false end
			waypoint = { uiMapID = point.uiMapID, position = { x = point.position.x, y = point.position.y }, z = point.z }
			Fire("USER_WAYPOINT_UPDATED")
			return true
		end,
		GetUserWaypoint = function()
			if waypoint then return UiMapPoint.CreateFromCoordinates(waypoint.uiMapID, waypoint.position.x,
				waypoint.position.y, waypoint.z) end
		end,
		HasUserWaypoint = function() return waypoint ~= nil end,
		GetUserWaypointPositionForMap = function(uiMapID)
			return waypoint and Translate(waypoint.uiMapID, waypoint.position, uiMapID)
		end,
		-- USER_WAYPOINT_UPDATED; a super-tracked waypoint stops being tracked first.
		ClearUserWaypoint = function()
			if not waypoint then return end
			if C_SuperTrack.IsSuperTrackingUserWaypoint() then C_SuperTrack.SetSuperTrackedUserWaypoint(false) end
			waypoint = nil
			Fire("USER_WAYPOINT_UPDATED")
		end,
		-- The child map under the map position (a continent's zone), else the map itself.
		GetMapInfoAtPosition = function(uiMapID, mapX, mapY)
			local rect = RectAt(uiMapID, mapX, mapY)
			if not rect then return nil end
			local y, x = ToWorld(rect, mapX, mapY)
			local child = Smallest(rect.instance, y, x, function(_, id) return MapRow(id)[2] == uiMapID end)
			if child then return MapInfo(child.uiMapID) end
			if Contains(rect, y, x) then return MapInfo(uiMapID) end
		end,
	}

	_G.C_TaxiMap = {
		GetAllTaxiNodes = function(uiMapID) return MapList("TaxiNodes", uiMapID) end,
		GetTaxiNodesForMap = function(uiMapID) return MapList("TaxiNodes", uiMapID) end,
		ShouldMapShowTaxiNodes = function(uiMapID) return #MapList("TaxiNodes", uiMapID) > 0 end,
	}
	_G.C_DeathInfo = {
		GetGraveyardsForMap = function(uiMapID) return MapList("Graveyards", uiMapID) end,
		GetCorpseMapPosition = function() return nil end,
		GetDeathReleasePosition = function() return nil end,
		GetSelfResurrectOptions = function() return {} end,
	}
	-- Map content the mock has no data for: Blizzard's world map asks for it on each map.
	_G.C_TaskQuest = {
		GetQuestsOnMap = function() return {} end,
		GetThreatQuests = function() return {} end,
		IsActive = function() return false end,
		DoesMapShowTaskQuestObjectives = function() return false end,
		RequestPreloadRewardData = function() end,
		GetQuestLocation = function() return nil end,
		GetQuestTimeLeftSeconds = function() return nil end,
		GetQuestInfoByQuestID = function() return nil end,
	}
	_G.C_ContentTracking = {
		GetTrackablesOnMap = function() return {} end,
		GetCollectableSourceTypes = function() return {} end,
		IsTracking = function() return false end,
	}
	_G.C_ContributionCollector = { GetContributionCollectorsForMap = function() return {} end }
	_G.C_EventScheduler = { CanShowEvents = function() return false end }
	_G.C_Garrison = { GetGarrisonPlotsInstancesForMap = function() return {} end }
	_G.C_GossipInfo = { GetPoiForUiMapID = function() return nil end }
	_G.C_Housing = { IsOnNeighborhoodMap = function() return false end, IsInsideHouse = function() return false end }
	_G.C_InvasionInfo = { GetInvasionForUiMapID = function() return nil end }
	_G.C_Navigation = { GetNextWaypointForMap = function() return nil end }
	_G.C_PetInfo = { GetPetTamersForMap = function() return {} end }
	_G.C_ResearchInfo = { GetDigSitesForMap = function() return {} end }
	_G.C_QuestHub = {
		IsAreaPOICurrentlyRelatedToHub = function() return false end,
		IsQuestCurrentlyRelatedToHub = function() return false end,
	}
	_G.C_AreaPoiInfo = {
		GetDelvesForMap = function() return {} end,
		GetDragonridingRacesForMap = function() return {} end,
		GetEventsForMap = function() return {} end,
		GetQuestHubsForMap = function() return {} end,
		GetAreaPOIForMap = function(uiMapID)
			local ids = {}
			for i, poi in ipairs(mapData.AreaPOIs[uiMapID] or {}) do ids[i] = poi.areaPoiID end
			return ids
		end,
		GetAreaPOIInfo = function(uiMapID, areaPoiID)
			local poi = FindOnMap("AreaPOIs", uiMapID, "areaPoiID", areaPoiID)
			return poi and Out(poi)
		end,
		GetAreaPOISecondsLeft = function() return 0 end,
		IsAreaPOITimed = function() return false end,
	}
	_G.C_MapExplorationInfo = {
		GetExploredAreaIDsAtPosition = function(uiMapID)
			local explored = mapData.Exploration[uiMapID]
			if explored and explored.areaIDs and #explored.areaIDs > 0 then return Copy(explored.areaIDs) end
		end,
		GetExploredMapTextures = function(uiMapID)
			local explored = mapData.Exploration[uiMapID]
			return Copy(explored and explored.textures or {})
		end,
	}
	_G.C_VignetteInfo = {
		GetVignettes = function()
			local guids = {}
			for i, vignette in ipairs(vignettes) do guids[i] = vignette.vignetteGUID end
			return guids
		end,
		GetVignetteInfo = function(guid)
			for _, vignette in ipairs(vignettes) do
				if vignette.vignetteGUID == guid then
					local info = Copy(vignette)
					info.uiMapID, info.position = nil, nil
					return info
				end
			end
		end,
		FindBestUniqueVignette = function() return nil end,
		GetVignettePosition = function(guid, uiMapID)
			for _, vignette in ipairs(vignettes) do
				local position = vignette.vignetteGUID == guid and vignette.position
					and Translate(vignette.uiMapID, vignette.position, uiMapID)
				if position then return position, vignette.facing end
			end
		end,
	}
	-- The open world: no scenario, instance, world PvP zone or battleground flag.
	_G.C_Scenario = { IsInScenario = function() return false end }
	_G.IsInInstance = function() return false, "none" end
	_G.IsInActiveWorldPVP = function() return false end
	_G.GetNumBattlefieldFlagPositions = function() return 0 end
	_G.GetWorldMapActionButtonSpellInfo = function() return nil end
	_G.ShouldShowIslandsWeeklyPOI = function() return false end
	_G.C_EncounterJournal = {
		GetDungeonEntrancesForMap = function(uiMapID) return MapList("DungeonEntrances", uiMapID) end,
		GetEncountersOnMap = function() return {} end,
	}
	_G.C_QuestLine = {
		GetAvailableQuestLines = function(uiMapID) return MapList("QuestLines", uiMapID) end,
		GetQuestLineInfo = function(questID, uiMapID)
			local line = FindOnMap("QuestLines", uiMapID, "questID", questID)
			return line and Copy(line)
		end,
		GetQuestLineQuests = function(questLineID)
			local line = FindOnMap("QuestLines", nil, "questLineID", questLineID)
			return Copy(line and line.questIDs or {})
		end,
		IsComplete = function(questLineID)
			local line = FindOnMap("QuestLines", nil, "questLineID", questLineID)
			return line ~= nil and line.isComplete == true
		end,
		GetForceVisibleQuests = function() return {} end,
		QuestLineIgnoresAccountCompletedFiltering = function() return false end,
		RequestQuestLinesForMap = function() end,
	}
end

-- Resets the world for `mock` (Mock.Install): the player standing outdoors
-- in Stormwind City's Trade District, facing north, no map data.
function World.Install(mock)
	Mock = mock
	player = { instance = 0, y = -8833, x = 622, facing = 0, speed = 0, indoors = false, flying = false,
		swimming = false, falling = false, taxi = false, runSpeed = RUN_SPEED, flightSpeed = FLIGHT_SPEED,
		swimSpeed = SWIM_SPEED }
	mapData = { TaxiNodes = {}, Graveyards = {}, AreaPOIs = {}, QuestLines = {}, Exploration = {}, DungeonEntrances = {} }
	vignettes, waypoint, mapLevels, clock, professions, criteria = {}, nil, {}, nil, {}, {}
	local rect = BestRect(player.instance, player.y, player.x, false)
	player.mapID = rect and rect.uiMapID
	Mock.zone, Mock.subZone = rect and ZoneName(rect) or "", ""
	InstallReaders()
end

return World
