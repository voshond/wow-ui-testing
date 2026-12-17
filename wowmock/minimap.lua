--[[
The Minimap's engine: zoom, view radius, pings, the quest, dig site and task
blobs, the rotate setting, tracking and the blips under the mouse. The
methods work on any Minimap object (the mock's own, or the one
Blizzard_Minimap's Minimap.xml makes); C_Minimap and the readers answer for
the global Minimap.

	local State = require("wowmock.state")
	Minimap:SetZoom(3)
	C_Minimap.GetViewRadius()           -- 133.33 yards outdoors at zoom 3
	Minimap:PingLocation(10, -5)        -- MINIMAP_PING("player", -5, 10)
	State.SetTracking({ { name = "Find Herbs", spellID = 2383, active = true } })
	State.SetMinimapBlips({ { name = "Peacebloom", y = -8840, x = 610 } })
	State.GetMinimap()                  -- zoom, pings, blobs, tracking, ... for specs

Zoom: GetZoomLevels is 6. The client keeps one zoom outdoors and one indoors
(its minimapZoom and minimapInsideZoom CVars), and GetZoom and SetZoom work on
the one for where the player is (State.SetIndoors). The view radius is half
the yards the Minimap shows across at that zoom, from the client's indoor and
outdoor tables (VIEW_INDOORS, VIEW_OUTDOORS: the sizes HereBeDragons-Pins and
warcraft.wiki.gg's Minimap API pages give).

Pings: PingLocation(x, y) takes Minimap units from the centre, up positive,
fires MINIMAP_PING("player", y, x), and GetPingPosition answers it.

Tracking starts empty, as for a character without tracking types;
State.SetTracking sets the list ({ name, texture, active, type, subType,
spellID, filterID }). C_Minimap.SetTracking fires MINIMAP_UPDATE_TRACKING.
Stand-in, not checked in game: turning one spell on turns the other spells
off (one tracking aura at a time).

Blips: State.SetMinimapBlips places named points in world yards (y north,
x west, as UnitPosition). C_TooltipInfo.GetMinimapMouseover answers the
names of the blips under the cursor (or the soft cursor's point:
SetUsingSoftCursor, UpdateMouseoverAtPoint) inside the view radius, turned
with the player's facing while the rotateMinimap CVar is on.

Unverified client details stay off until a spec sets Mock.minimapUnverified
to true (Mock.Install resets it to false):
  - the view radius is 0 for Mock.MINIMAP_ZOOM_FRAMES frames (Mock.Advance
    steps) after SetZoom changes the zoom, from the frame it was set in
  - a blip answers within a square of Mock.MINIMAP_BLIP_HIT screen units each
    side of where it sits, whatever the Minimap's scale or icon scale
Off, the radius follows the zoom at once and no blip answers the mouse: the
mock knows no hit size it trusts.
]]
local State = require("wowmock.state")

local Minimap = {}

local Mock -- the mock this engine is installed into (Minimap.Install)
local frame -- Mock.Advance steps since the install
local tracking, blips

-- The yards the Minimap shows across at each zoom.
local VIEW_INDOORS = { [0] = 300, 240, 180, 120, 80, 50 }
local VIEW_OUTDOORS = { [0] = 466 + 2 / 3, 400, 333 + 1 / 3, 266 + 2 / 3, 200, 133 + 1 / 3 }
local ZOOM_LEVELS = 6
local BLOBS = { "Quest", "Arch", "Task" }
local BLOB_PARTS = { "InsideAlpha", "InsideTexture", "OutsideAlpha", "OutsideTexture", "RingAlpha", "RingScalar",
	"RingTexture" }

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

local function ZoomCVar()
	return IsIndoors() and "minimapInsideZoom" or "minimapZoom"
end

local function Engine(minimap)
	local engine = minimap.__state.minimap
	if not engine then
		engine = { blobs = {} }
		minimap.__state.minimap = engine
	end
	return engine
end

local function InstallMethods()
	local Methods = Mock.Methods
	if Methods.GetZoomLevels then return end

	function Methods:GetZoomLevels() return ZOOM_LEVELS end
	function Methods:GetZoom() return tonumber(Mock.cvars[ZoomCVar()]) or 0 end
	-- A zoom outside 0..GetZoomLevels()-1 clamps to it.
	function Methods:SetZoom(zoom)
		assert(type(zoom) == "number", "bad argument #1 to 'SetZoom' (Usage: self:SetZoom(zoom))")
		zoom = math.max(0, math.min(ZOOM_LEVELS - 1, math.floor(zoom)))
		if zoom ~= Methods.GetZoom(self) then Engine(self).zoomedAt = frame end
		Mock.cvars[ZoomCVar()] = tostring(zoom)
	end

	function Methods:PingLocation(x, y)
		assert(type(x) == "number" and type(y) == "number", "bad argument to 'PingLocation' (Usage: self:PingLocation(x, y))")
		local engine = Engine(self)
		engine.ping = { x = x, y = y }
		engine.pings = engine.pings or {}
		engine.pings[#engine.pings + 1] = { x = x, y = y }
		Fire("MINIMAP_PING", "player", y, x)
	end
	function Methods:GetPingPosition()
		local ping = Engine(self).ping
		if ping then return ping.x, ping.y end
		return 0, 0
	end

	for _, blob in ipairs(BLOBS) do
		for _, part in ipairs(BLOB_PARTS) do
			Methods["Set" .. blob .. "Blob" .. part] = function(self, value)
				local blobs = Engine(self).blobs
				blobs[blob] = blobs[blob] or {}
				blobs[blob][part] = value
			end
		end
	end

	function Methods:SetIconScale(scale) Engine(self).iconScale = scale end
	function Methods:SetUsingSoftCursor(using) Engine(self).softCursor = using == true end
	-- The soft cursor's point, in screen units; it moves only while the soft cursor is on.
	function Methods:UpdateMouseoverAtPoint(x, y)
		local engine = Engine(self)
		if engine.softCursor then engine.mouseover = { x = x, y = y } end
	end
	function Methods:UpdateBlips() end
end

-- Blips ---------------------------------------------------------------------------

local function ViewRadius()
	local minimap = _G.Minimap
	local zoomedAt = minimap and Engine(minimap).zoomedAt
	if Mock.minimapUnverified and zoomedAt and frame - zoomedAt < Mock.MINIMAP_ZOOM_FRAMES then return 0 end
	local zoom = minimap and minimap:GetZoom() or 0
	return (IsIndoors() and VIEW_INDOORS or VIEW_OUTDOORS)[zoom] / 2
end

local function Rotates()
	return Mock.cvars.rotateMinimap == "1" and not Minimap.ignoreRotate
end

-- The names of the blips within the hit square around (x, y) screen units.
local function BlipsAt(minimap, x, y)
	if not (Mock.minimapUnverified and minimap:IsVisible()) then return nil end
	local left, bottom, width, height = minimap:GetRect()
	local playerY, playerX = UnitPosition("player")
	if not (left and playerY) then return nil end
	local scale = minimap:GetEffectiveScale()
	local radius = ViewRadius()
	if radius <= 0 then return nil end
	local yardsPerUnit = radius / (width / 2)
	local turn = Rotates() and -GetPlayerFacing() or 0
	local cos, sin = math.cos(turn), math.sin(turn)
	local hit = Mock.MINIMAP_BLIP_HIT
	local names
	for _, blip in ipairs(blips) do
		local east, north = playerX - blip.x, blip.y - playerY
		if east * east + north * north <= radius * radius then
			local right, up = east * cos - north * sin, east * sin + north * cos
			local blipX = (left + width / 2 + right / yardsPerUnit) * scale
			local blipY = (bottom + height / 2 + up / yardsPerUnit) * scale
			if math.abs(x - blipX) <= hit and math.abs(y - blipY) <= hit then
				names = names or {}
				names[#names + 1] = blip.name
			end
		end
	end
	return names
end

local function MinimapMouseover()
	local minimap = _G.Minimap
	if not minimap then return nil end
	local engine = Engine(minimap)
	local point = engine.softCursor and engine.mouseover or not engine.softCursor and Mock.cursor
	local names = point and BlipsAt(minimap, point.x, point.y)
	if not names then return nil end
	return { type = Enum.TooltipDataType.MinimapMouseover, lines = {
		{ type = 0, leftText = table.concat(names, "\n"), leftColor = CreateColor(1, 1, 1, 1) } } }
end

-- Tracking ------------------------------------------------------------------------

local function TrackingInfo(index)
	local entry = tracking[index]
	if not entry then return nil end
	return { name = entry.name, texture = entry.texture or 136456, active = entry.active == true,
		type = entry.type or (entry.spellID and "spell" or "other"), subType = entry.subType or -1, spellID = entry.spellID }
end

local function SetTracking(index, on)
	local entry = tracking[index]
	if not entry then return end
	if on and entry.spellID then
		for _, other in ipairs(tracking) do
			if other.spellID then other.active = false end
		end
	end
	entry.active = on == true
	Fire("MINIMAP_UPDATE_TRACKING")
end

local function IsFilteredOut(filter)
	for _, entry in ipairs(tracking) do
		if entry.filterID == filter then return not entry.active end
	end
	return false
end

-- State setters -------------------------------------------------------------------

-- The tracking types, in the order C_Minimap.GetTrackingInfo numbers them.
function State.SetTracking(list)
	assert(type(list) == "table", "State.SetTracking(list)")
	tracking = Copy(list)
	Fire("MINIMAP_UPDATE_TRACKING")
end

-- Named points ({ name, y, x } in world yards) the minimap mouseover answers.
function State.SetMinimapBlips(list)
	assert(type(list) == "table", "State.SetMinimapBlips(list)")
	blips = Copy(list)
end

-- The global Minimap's engine state, for specs: zoom (outdoors and indoors),
-- the last ping and every ping, the blob settings by blob and part, the icon
-- scale, the inset, the ground and rotation switches and the tracking list.
function State.GetMinimap()
	local engine = _G.Minimap and Engine(_G.Minimap) or { blobs = {} }
	return Copy({
		zoom = tonumber(Mock.cvars.minimapZoom) or 0, insideZoom = tonumber(Mock.cvars.minimapInsideZoom) or 0,
		ping = engine.ping, pings = engine.pings or {}, blobs = engine.blobs, iconScale = engine.iconScale,
		inset = Minimap.inset, drawGround = Minimap.drawGround, ignoreRotate = Minimap.ignoreRotate,
		tracking = tracking,
	})
end

-- Readers -------------------------------------------------------------------------

-- C_TooltipInfo.GetMinimapMouseover. State.Install makes C_TooltipInfo anew,
-- so Mock.Install and Mock.InstallUI each add it after.
function Minimap.InstallTooltipInfo()
	C_TooltipInfo.GetMinimapMouseover = MinimapMouseover
end

local function InstallReaders()
	_G.C_Minimap = {
		GetViewRadius = ViewRadius,
		GetUiMapID = function() return C_Map.GetBestMapForUnit("player") end,
		ShouldUseHybridMinimap = function() return false end,
		SetMinimapInsetInfo = function(minAngle, maxAngle, scalar)
			Minimap.inset = { minAngle = minAngle, maxAngle = maxAngle, scalar = scalar }
		end,
		ClearMinimapInsetInfo = function() Minimap.inset = nil end,
		GetDrawGroundTextures = function() return Minimap.drawGround end,
		SetDrawGroundTextures = function(draw) Minimap.drawGround = draw == true end,
		IsRotateMinimapIgnored = function() return Minimap.ignoreRotate end,
		SetIgnoreRotateMinimap = function(ignore) Minimap.ignoreRotate = ignore == true end,
		GetNumTrackingTypes = function() return #tracking end,
		GetTrackingInfo = TrackingInfo,
		GetTrackingFilter = function(index)
			local entry = tracking[index]
			return entry and { spellID = entry.spellID, filterID = entry.filterID }
		end,
		SetTracking = SetTracking,
		ClearAllTracking = function()
			for _, entry in ipairs(tracking) do entry.active = false end
			Fire("MINIMAP_UPDATE_TRACKING")
		end,
		IsFilteredOut = IsFilteredOut,
		GetDefaultTrackingValue = function() return false end,
		IsTrackingHiddenQuests = function() return false end,
		IsTrackingAccountCompletedQuests = function() return false end,
		CanTrackBattlePets = function() return false end,
		IsTrackingBattlePets = function() return false end,
		GetNumQuestPOIWorldEffects = function() return 0 end,
		IsInsideQuestBlob = function() return false end,
	}
	Minimap.InstallTooltipInfo()
	-- What Blizzard_Minimap's cluster asks of systems the mock has no data for:
	-- no garrison, house, covenant, pending invite or event link.
	local function Empty() return nil end
	for name, namespace in pairs({
		C_Garrison = { GetLandingPageGarrisonType = function() return 0 end,
			IsLandingPageMinimapButtonVisible = function() return false end },
		C_Housing = { IsInsideHouse = function() return false end },
		C_Covenants = { GetActiveCovenantID = function() return 0 end, GetCovenantData = Empty },
		C_Calendar = { GetNumPendingInvites = function() return 0 end },
		C_CraftingOrders = { GetPersonalOrdersInfo = function() return {} end },
		C_ExternalEventURL = { HasURL = function() return false end, CanShow = function() return false end,
			IsNew = function() return false end, LaunchURL = Empty },
	}) do
		if rawget(_G, name) == nil then _G[name] = namespace end
	end
end

-- Moves the frame count one Mock.Advance step on.
function Minimap.Step()
	frame = frame + 1
end

-- Resets the engine for `mock` (Mock.Install): zoom 0 indoors and outdoors,
-- rotation off, the ground drawn, no tracking types, blips or pings.
function Minimap.Install(mock)
	Mock = mock
	frame = 0
	tracking, blips = {}, {}
	Minimap.inset, Minimap.drawGround, Minimap.ignoreRotate = nil, true, false
	Mock.minimapUnverified = false
	Mock.MINIMAP_ZOOM_FRAMES = 2
	Mock.MINIMAP_BLIP_HIT = 8 -- 7.84 Minimap units at a scale of 1.02, measured once
	for name, value in pairs({ minimapZoom = "0", minimapInsideZoom = "0", rotateMinimap = "0" }) do
		Mock.cvars[name] = value
	end
	InstallMethods()
	InstallReaders()
end

return Minimap
