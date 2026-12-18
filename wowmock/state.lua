--[[
Game state for scenarios: units, health, power, absorbs, auras, casts,
combat, target, focus, pet, boss units and the group. Each setter stores the
state and fires the events the client fires for that change, so an addon
updates itself as in the game. The client's unit and aura functions
(UnitHealth, UnitCastingInfo, C_UnitAuras.GetAuraDataByIndex, ...) read the
same state.

	local State = require("wowmock.state")
	State.Preset("party")
	State.SetHealth("party2", 1200, 4000)
	State.AddAura("party2", { name = "Renew", spellId = 139, duration = 15 })
	State.StartCast("target", { name = "Fireball", spellId = 133, duration = 3 })

Mock.Install() gives a plain client: every unit token answers with the
player's sample values until a scenario defines units. Mock.InstallUI()
switches to the restricted client: the sample unit becomes the old secret
one (500 of 1000 health, a Fireball cast), and every reader the snapshot
marks as secret under unit restrictions returns secrets. Aura fields are
secret while Mock.aurasSecret is true. State.Clear() (and every preset)
drops the sample unit, so only the units a scenario sets exist.

The same unit can stand behind several tokens (SetTarget("party2"), the
player as raid1): a change fires its unit events once per token.

The group setters also keep its leader and the invites (SetGroupLeader,
RequestInvite, C_PartyInfo.InviteUnit).

wowmock/world.lua adds the world and map setters (SetPosition, SetZone, ...),
wowmock/items.lua bags, items, the trade window and friends (SetBags, OpenTrade, ...),
wowmock/quests.lua the quest log (SetQuests, UpdateQuest, ...).
]]
local State = {}

-- Mock.assignedRole's default: UnitGroupRolesAssignedEnum reads the state.
-- Any other value a spec sets, nil included, answers for every unit.
State.ROLE_FROM_STATE = setmetatable({}, { __tostring = function() return "<role from state>" end })

local Mock -- the mock this state is installed into (State.Install)
local units -- token -> unit record, or false for a token without a unit
local fallback -- the sample unit unset tokens copy, or nil
local restricted -- readers return secrets where the client may
local leader -- the group leader's unit record, or nil outside a group
local invites -- { sent = { name, ... }, incoming = { name, answer }? } (InviteUnit, RequestInvite)
local nextGuid, nextAuraID, nextCastID

-- Base unit tokens; any of them may be followed by "target" ("targettarget").
local TOKENS = { "^player$", "^target$", "^focus$", "^pet$", "^mouseover$", "^vehicle$", "^npc$",
	"^party[1-4]$", "^partypet[1-4]$", "^raid%d+$", "^raidpet%d+$", "^boss[1-8]$", "^arena[1-5]$",
	"^nameplate%d+$" }

local function IsToken(unit)
	if type(unit) ~= "string" then return false end
	local base = unit:lower()
	while base ~= "target" and base:find("target$") do base = base:sub(1, -7) end
	for _, pattern in ipairs(TOKENS) do
		if base:find(pattern) then return true end
	end
	return false
end

local function CheckToken(unit)
	assert(IsToken(unit), "not a unit token: " .. tostring(unit))
	return unit:lower()
end

local RACES = { Human = 1, Orc = 2, Dwarf = 3, NightElf = 4, Scourge = 5, Tauren = 6, Gnome = 7, Troll = 8 }
local ROLES = { TANK = "Tank", HEALER = "Healer", DAMAGER = "Damage" }
local POWER_TYPES = { MANA = "Mana", RAGE = "Rage", FOCUS = "Focus", ENERGY = "Energy", RUNIC_POWER = "RunicPower",
	COMBO_POINTS = "ComboPoints" }

-- A new unit's values where a scenario gives none.
local DEFAULTS = {
	level = 60, race = "Human", class = "WARRIOR", isPlayer = true, connected = true, reaction = 5,
	classification = "normal", role = "NONE", health = 1000, healthMax = 1000, powerType = "MANA",
	power = 0, powerMax = 0, absorb = 0, healAbsorb = 0, incomingHeals = 0,
}

-- The units Mock.Install and Mock.InstallUI answer with before a scenario
-- sets any (what their hard-coded unit API returned before).
State.PLAIN_SAMPLE = { name = "Tester", realm = "TestRealm", class = "WARRIOR", race = "Human",
	guid = "Player-1-00000001", health = 1000, healthMax = 1000, powerType = "RAGE", power = 0, powerMax = 100 }
State.RESTRICTED_SAMPLE = { name = "name", realm = "realm", level = 30, class = "WARRIOR", race = "Human",
	creatureType = "Beast", reaction = 2, classification = "elite", role = "TANK",
	health = 500, healthMax = 1000, powerType = "MANA", power = 300, powerMax = 600,
	absorb = 100, healAbsorb = 0, incomingHeals = 50,
	cast = { name = "Fireball", spellId = 133, icon = 135812, startMs = 0, endMs = 3000, castID = 1,
		notInterruptible = true },
	channel = { name = "Drain Life", spellId = 689, icon = 136169, startMs = 0, endMs = 5000,
		notInterruptible = true } }

local function Copy(value)
	if type(value) ~= "table" or Mock.IsSecret(value) then return value end
	local copy = {}
	for key, field in pairs(value) do copy[key] = Copy(field) end
	return copy
end

local function NewUnit(fields)
	local unit = Copy(DEFAULTS)
	for key, value in pairs(Copy(fields or {})) do unit[key] = value end
	unit.auras = unit.auras or {}
	if unit.guid == nil then
		nextGuid = nextGuid + 1
		unit.guid = string.format(unit.isPlayer and "Player-1-%08X" or "Creature-0-1-0-1-%d-%08X", nextGuid,
			nextGuid)
	end
	return unit
end

-- The unit behind a token: its own record, a copy of the sample unit, or
-- nil. The sample answers for any string, as the old mock did.
local function Find(unit)
	if type(unit) ~= "string" then return nil end
	unit = unit:lower()
	local record = units[unit]
	if record == nil and fallback then
		record = Copy(fallback)
		units[unit] = record
	end
	return record or nil
end

-- The unit a setter changes, created from the defaults when there is none.
local function Own(unit)
	unit = CheckToken(unit)
	local record = Find(unit)
	if not record then
		record = NewUnit({ name = unit })
		units[unit] = record
	end
	return record
end

-- Every token the unit stands behind, `first` first.
local function TokensOf(record, first)
	local tokens = {}
	for token, other in pairs(units) do
		if other == record and token ~= first then tokens[#tokens + 1] = token end
	end
	table.sort(tokens)
	table.insert(tokens, 1, first)
	return tokens
end

local function Fire(event, ...)
	assert(Mock.API.Snapshot().events[event], event .. " is not a client event")
	Mock.FireEvent(event, ...)
end

-- Fires a unit event once for each token of `unit`.
local function FireUnit(event, unit, ...)
	for _, token in ipairs(TokensOf(units[unit], unit)) do Fire(event, token, ...) end
end

-- A value as the restricted client returns it.
local function Hide(value)
	if restricted and value ~= nil and not Mock.IsSecret(value) then return Mock.Secret(value) end
	return value
end

local function HideAll(...)
	local values = { ... }
	for i = 1, select("#", ...) do values[i] = Hide(values[i]) end
	return unpack(values, 1, select("#", ...))
end

-- Values as the restricted client returns them, for the readers of the
-- other state modules (wowmock/world.lua).
State.HideAll = HideAll

local function ClassInfo(classFile)
	for classID, class in pairs(Mock.CLASSES) do
		if class[2] == classFile then return class[1], classFile, classID end
	end
	return classFile, classFile, nil
end

local function PowerTypeID(token)
	return Enum.PowerType[POWER_TYPES[token] or "Mana"]
end

-- Health, power and absorbs --------------------------------------------------

-- Sets health (and maximum health when given): UNIT_HEALTH, UNIT_MAXHEALTH.
function State.SetHealth(unit, current, maximum)
	local record = Own(unit)
	unit = unit:lower()
	local maxChanged = maximum ~= nil and maximum ~= record.healthMax
	record.health, record.healthMax = current, maximum or record.healthMax
	if maxChanged then FireUnit("UNIT_MAXHEALTH", unit) end
	FireUnit("UNIT_HEALTH", unit)
end

-- Sets power, and optionally maximum power and the power type ("MANA",
-- "RAGE", "ENERGY", ...): UNIT_DISPLAYPOWER, UNIT_MAXPOWER, UNIT_POWER_UPDATE.
function State.SetPower(unit, current, maximum, powerType)
	local record = Own(unit)
	unit = unit:lower()
	local typeChanged = powerType ~= nil and powerType ~= record.powerType
	local maxChanged = maximum ~= nil and maximum ~= record.powerMax
	record.power, record.powerMax, record.powerType = current, maximum or record.powerMax, powerType or record.powerType
	if typeChanged then FireUnit("UNIT_DISPLAYPOWER", unit) end
	if maxChanged or typeChanged then FireUnit("UNIT_MAXPOWER", unit, record.powerType) end
	FireUnit("UNIT_POWER_UPDATE", unit, record.powerType)
end

local ABSORB_EVENTS = { absorb = "UNIT_ABSORB_AMOUNT_CHANGED", healAbsorb = "UNIT_HEAL_ABSORB_AMOUNT_CHANGED",
	incomingHeals = "UNIT_HEAL_PREDICTION" }

-- Sets { absorb = n, healAbsorb = n, incomingHeals = n } (any of them):
-- UNIT_ABSORB_AMOUNT_CHANGED, UNIT_HEAL_ABSORB_AMOUNT_CHANGED, UNIT_HEAL_PREDICTION.
function State.SetAbsorbs(unit, amounts)
	local record = Own(unit)
	unit = unit:lower()
	for _, key in ipairs({ "absorb", "healAbsorb", "incomingHeals" }) do
		if amounts[key] ~= nil then
			record[key] = amounts[key]
			FireUnit(ABSORB_EVENTS[key], unit)
		end
	end
end

-- Unit fields ----------------------------------------------------------------

-- Fields SetUnit hands to the setters above.
local VALUE_FIELDS = { health = true, healthMax = true, power = true, powerMax = true, powerType = true,
	absorb = true, healAbsorb = true, incomingHeals = true }

-- The event each other field fires when it changes, in firing order.
local FIELD_EVENTS = {
	{ "UNIT_NAME_UPDATE", { "name", "surname", "realm", "class", "race", "guid", "isPlayer", "creatureType" } },
	{ "UNIT_LEVEL", { "level" } },
	{ "UNIT_CONNECTION", { "connected" } },
	{ "UNIT_FLAGS", { "dead", "ghost", "inCombat" } },
	{ "UNIT_FACTION", { "reaction", "canAttack", "classification" } },
	{ "PLAYER_ROLES_ASSIGNED", { "role" } },
}

-- A unit's world position (UnitPosition): set without an event, as the client sends none.
local POSITION_FIELDS = { y = true, x = true, instance = true }

local KNOWN_FIELDS = {}
for key in pairs(VALUE_FIELDS) do KNOWN_FIELDS[key] = true end
for key in pairs(POSITION_FIELDS) do KNOWN_FIELDS[key] = true end
for _, entry in ipairs(FIELD_EVENTS) do
	for _, key in ipairs(entry[2]) do KNOWN_FIELDS[key] = true end
end

--[[
Sets any unit fields and fires their events. Fields: name, surname, realm,
class (a class file such as "PRIEST"), race ("NightElf"), level, guid, isPlayer,
connected, dead, ghost, inCombat, reaction (1 hated to 8 exalted), canAttack,
classification ("elite"), creatureType, role ("TANK", "HEALER", "DAMAGER",
"NONE"), the health, power and absorb fields of the setters above, and a
world position (y, x, instance; the player's goes through State.SetPosition).
The player's inCombat goes through SetCombat. SetUnit changes a unit;
SetTarget, SetGroup and the like change which unit a token is.
]]
function State.SetUnit(unit, fields)
	for key in pairs(fields) do assert(KNOWN_FIELDS[key], "SetUnit: unknown field " .. tostring(key)) end
	local record = Own(unit)
	unit = unit:lower()
	local isPlayer = unit == "player"
	local fired = {}
	for _, entry in ipairs(FIELD_EVENTS) do
		local changed = false
		for _, key in ipairs(entry[2]) do
			if fields[key] ~= nil and fields[key] ~= record[key] and not (isPlayer and key == "inCombat") then
				record[key] = fields[key]
				changed = true
			end
		end
		if changed then fired[#fired + 1] = entry[1] end
	end
	for _, event in ipairs(fired) do
		if event == "PLAYER_ROLES_ASSIGNED" then Fire(event)
		elseif event == "UNIT_CONNECTION" then FireUnit(event, unit, record.connected)
		else FireUnit(event, unit) end
	end
	if fields.health ~= nil or fields.healthMax ~= nil then
		State.SetHealth(unit, fields.health or record.health, fields.healthMax)
	end
	if fields.power ~= nil or fields.powerMax ~= nil or fields.powerType ~= nil then
		State.SetPower(unit, fields.power or record.power, fields.powerMax, fields.powerType)
	end
	if fields.absorb ~= nil or fields.healAbsorb ~= nil or fields.incomingHeals ~= nil then
		State.SetAbsorbs(unit, fields)
	end
	if isPlayer and fields.inCombat ~= nil then State.SetCombat(fields.inCombat) end
	for key in pairs(POSITION_FIELDS) do
		if fields[key] ~= nil and not isPlayer then record[key] = fields[key] end
	end
end

-- Auras ----------------------------------------------------------------------

-- AuraData fields an aura keeps, as GetAuraDataByIndex returns them.
local AURA_FIELDS = { "applications", "auraInstanceID", "canApplyAura", "charges", "dispelName", "duration",
	"expirationTime", "icon", "isBossAura", "isFromPlayerOrPlayerPet", "isHarmful", "isHelpful",
	"isNameplateOnly", "isRaid", "isStealable", "maxCharges", "name", "nameplateShowAll",
	"nameplateShowPersonal", "points", "sourceUnit", "spellId", "timeMod" }

local function AuraOut(aura)
	local data = {}
	for _, key in ipairs(AURA_FIELDS) do
		local value = aura[key]
		if Mock.aurasSecret and key ~= "auraInstanceID" and value ~= nil then value = Mock.Secret(value) end
		data[key] = value
	end
	return data
end

-- Whether an aura passes a filter string ("HELPFUL|PLAYER", "HARMFUL RAID").
local function Matches(aura, filter)
	local wants = {}
	for word in (filter or "HELPFUL"):upper():gmatch("[^|%s]+") do wants[word] = true end
	if wants.HARMFUL and not aura.isHarmful then return false end
	if not wants.HARMFUL and not aura.isHelpful then return false end
	if wants.PLAYER and not aura.isFromPlayerOrPlayerPet then return false end
	if wants.RAID and not aura.isRaid then return false end
	return true
end

local function Filtered(unit, filter, maxCount)
	local record, list = Find(unit), {}
	for _, aura in ipairs(record and record.auras or {}) do
		if Matches(aura, filter) and (not maxCount or #list < maxCount) then list[#list + 1] = aura end
	end
	return list
end

local function FindAura(record, auraInstanceID)
	for index, aura in ipairs(record and record.auras or {}) do
		if aura.auraInstanceID == auraInstanceID then return aura, index end
	end
end

local function FireAura(unit, updateInfo)
	local record = units[unit]
	for _, token in ipairs(TokensOf(record, unit)) do Fire("UNIT_AURA", token, updateInfo) end
end

--[[
Adds an aura and returns its auraInstanceID: UNIT_AURA with addedAuras.
Takes AuraData fields (name, spellId, icon, applications, duration,
dispelName, sourceUnit, isStealable, isBossAura, isRaid, ...); isHarmful
makes it a debuff. Duration in seconds; expirationTime follows from GetTime().
]]
function State.AddAura(unit, fields)
	local record = Own(unit)
	unit = unit:lower()
	nextAuraID = nextAuraID + 1
	local aura = { applications = 0, duration = 0, icon = 136243, timeMod = 1, canApplyAura = false,
		isBossAura = false, isRaid = false, isStealable = false, isNameplateOnly = false,
		nameplateShowAll = false, nameplateShowPersonal = false, charges = 0, maxCharges = 0, points = {} }
	for key, value in pairs(fields) do aura[key] = value end
	aura.auraInstanceID = nextAuraID
	aura.isHarmful = aura.isHarmful == true
	aura.isHelpful = not aura.isHarmful
	aura.expirationTime = fields.expirationTime or (aura.duration > 0 and Mock.time + aura.duration or 0)
	aura.isFromPlayerOrPlayerPet = aura.sourceUnit == "player" or aura.sourceUnit == "pet"
	record.auras[#record.auras + 1] = aura
	FireAura(unit, { isFullUpdate = false, addedAuras = { AuraOut(aura) } })
	return aura.auraInstanceID
end

-- Changes fields of an aura (applications, duration, ...): UNIT_AURA with
-- updatedAuraInstanceIDs. A new duration restarts it from GetTime().
function State.UpdateAura(unit, auraInstanceID, fields)
	local record = Own(unit)
	unit = unit:lower()
	local aura = assert(FindAura(record, auraInstanceID), "no aura " .. tostring(auraInstanceID) .. " on " .. unit)
	for key, value in pairs(fields) do aura[key] = value end
	if fields.duration and not fields.expirationTime then
		aura.expirationTime = aura.duration > 0 and Mock.time + aura.duration or 0
	end
	FireAura(unit, { isFullUpdate = false, updatedAuraInstanceIDs = { auraInstanceID } })
end

-- Removes an aura: UNIT_AURA with removedAuraInstanceIDs.
function State.RemoveAura(unit, auraInstanceID)
	local record = Own(unit)
	unit = unit:lower()
	local _, index = FindAura(record, auraInstanceID)
	assert(index, "no aura " .. tostring(auraInstanceID) .. " on " .. unit)
	table.remove(record.auras, index)
	FireAura(unit, { isFullUpdate = false, removedAuraInstanceIDs = { auraInstanceID } })
end

-- Removes every aura of a unit: UNIT_AURA with isFullUpdate.
function State.ClearAuras(unit)
	local record = Own(unit)
	record.auras = {}
	FireAura(unit:lower(), { isFullUpdate = true })
end

-- Casts ----------------------------------------------------------------------

--[[
Starts a cast: UNIT_SPELLCAST_START, or UNIT_SPELLCAST_CHANNEL_START with
channel = true. Fields: name, spellId, icon, duration (seconds, from
GetTime()), notInterruptible, channel. Returns the cast's castID.
]]
function State.StartCast(unit, fields)
	local record = Own(unit)
	unit = unit:lower()
	nextCastID = nextCastID + 1
	local startMs = Mock.time * 1000
	local cast = { name = fields.name, spellId = fields.spellId, icon = fields.icon or 136243, startMs = startMs,
		endMs = startMs + (fields.duration or 1.5) * 1000, notInterruptible = fields.notInterruptible == true,
		castID = string.format("Cast-3-1-1-1-%d-%010X", fields.spellId or 0, nextCastID) }
	if fields.channel then
		record.channel, record.cast = cast, nil
		FireUnit("UNIT_SPELLCAST_CHANNEL_START", unit, Hide(cast.castID), Hide(cast.spellId))
	else
		record.cast, record.channel = cast, nil
		FireUnit("UNIT_SPELLCAST_START", unit, Hide(cast.castID), Hide(cast.spellId))
	end
	return cast.castID
end

local CAST_RESULTS = { succeeded = "UNIT_SPELLCAST_SUCCEEDED", interrupted = "UNIT_SPELLCAST_INTERRUPTED",
	failed = "UNIT_SPELLCAST_FAILED" }

-- Ends the unit's cast or channel: UNIT_SPELLCAST_STOP (or _CHANNEL_STOP),
-- then the result's event. Result: "succeeded" (default for casts),
-- "interrupted", "failed", or nil for a channel that ran out.
function State.StopCast(unit, result)
	local record = Own(unit)
	unit = unit:lower()
	local cast, channel = record.cast or record.channel, record.channel ~= nil
	assert(cast, unit .. " is not casting")
	record.cast, record.channel = nil, nil
	if result == nil and not channel then result = "succeeded" end
	local castID, spellID = Hide(cast.castID), Hide(cast.spellId)
	FireUnit(channel and "UNIT_SPELLCAST_CHANNEL_STOP" or "UNIT_SPELLCAST_STOP", unit, castID, spellID)
	if result then
		FireUnit(assert(CAST_RESULTS[result], "unknown cast result " .. tostring(result)), unit, castID, spellID)
	end
end

-- Combat ---------------------------------------------------------------------

-- Enters or leaves combat. PLAYER_REGEN_DISABLED fires before lockdown
-- starts and PLAYER_REGEN_ENABLED after it ends, as in the client.
function State.SetCombat(inCombat)
	inCombat = inCombat == true
	if inCombat == (Mock.inCombat == true) then return end
	local player = Own("player")
	if inCombat then Fire("PLAYER_REGEN_DISABLED") end
	Mock.inCombat, player.inCombat = inCombat, inCombat
	FireUnit("UNIT_FLAGS", "player")
	if not inCombat then Fire("PLAYER_REGEN_ENABLED") end
end

-- Who a token is ---------------------------------------------------------------

-- The event the client fires when the unit behind a token changes.
local function FireIdentity(unit)
	if unit == "target" then
		Fire("PLAYER_TARGET_CHANGED")
		FireUnit("UNIT_TARGET", "player")
	elseif unit == "focus" then Fire("PLAYER_FOCUS_CHANGED")
	elseif unit == "pet" then Fire("UNIT_PET", "player")
	elseif unit:find("^partypet") then Fire("UNIT_PET", "party" .. unit:match("%d+$"))
	elseif unit:find("^boss") then Fire("INSTANCE_ENCOUNTER_ENGAGE_UNIT")
	elseif unit:find("^arena") then Fire("ARENA_OPPONENT_UPDATE", unit, units[unit] and "seen" or "cleared")
	end
end

-- Puts a unit behind a token: a table of SetUnit fields makes a new unit, a
-- token makes the same unit stand behind both, nil empties the token.
local function Assign(unit, value)
	unit = CheckToken(unit)
	if type(value) == "string" then
		value = assert(Find(value), "no unit behind " .. value)
	elseif type(value) == "table" then
		value = NewUnit(value)
	end
	units[unit] = value or false
end

function State.SetTarget(value) Assign("target", value); FireIdentity("target") end
function State.SetFocus(value) Assign("focus", value); FireIdentity("focus") end
function State.SetPet(value) Assign("pet", value); FireIdentity("pet") end
-- The unit the player talks or trades with ("npc"); the client fires no event for it.
function State.SetNpc(value) Assign("npc", value) end
function State.SetBoss(index, value)
	local unit = "boss" .. index
	Assign(unit, value)
	FireIdentity(unit)
end
function State.SetArena(index, value)
	local unit = "arena" .. index
	Assign(unit, value)
	FireIdentity(unit)
end

-- Removes the unit behind any token (and fires the token's identity event).
function State.RemoveUnit(unit)
	Assign(unit, nil)
	FireIdentity(unit:lower())
end

-- The index of the unit behind `record` in the party or raid tokens, or nil.
local function InGroup(record, prefix, count)
	for index = 1, count do
		if units[prefix .. index] == record then return index end
	end
end

--[[
Sets the group: { raid = true?, leader = token?, members = { fields, ... } }
with SetUnit fields for each member besides the player; nil leaves the
group. A party fills party1 to party4; a raid makes the player raid1 and
fills raid2 on, and a member's `subgroup` places it. Members' `pet` fields
make their pets. `leader` is the leader's token ("party2", "raid5"), the
player by default. Fires GROUP_ROSTER_UPDATE, then PARTY_LEADER_CHANGED when
another unit leads.
]]
function State.SetGroup(group)
	local members = group and group.members or {}
	local raid = group and group.raid == true
	assert(#members <= (raid and 39 or 4), "too many group members")
	for index = 1, 40 do
		units["raid" .. index], units["raidpet" .. index] = false, false
		if index <= 4 then units["party" .. index], units["partypet" .. index] = false, false end
	end
	Mock.raidSubgroups = {}
	local prefix, offset = raid and "raid" or "party", raid and 1 or 0
	if raid then units.raid1 = Own("player") end
	for index, fields in ipairs(members) do
		local member = Copy(fields)
		local pet, subgroup = member.pet, member.subgroup
		member.pet, member.subgroup = nil, nil
		local record = NewUnit(member)
		units[prefix .. (index + offset)] = record
		if pet then units[prefix .. "pet" .. (index + offset)] = NewUnit(pet) end
		if subgroup then Mock.raidSubgroups[index + offset] = subgroup end
	end
	Mock.inRaid = raid and #members > 0
	Mock.inParty = not raid and #members > 0
	Mock.groupSize = #members > 0 and #members + 1 or 0
	local old = leader
	leader = nil
	if #members > 0 then
		local token = group.leader and CheckToken(group.leader) or "player"
		leader = Find(token)
		assert(token == "player" or token:find("^" .. prefix .. "%d+$") and leader, "SetGroup: the leader "
			.. token .. " is not in the group")
	end
	Fire("GROUP_ROSTER_UPDATE")
	if leader ~= old then Fire("PARTY_LEADER_CHANGED") end
end

--[[
Makes the unit behind `unit` ("player", "party2", "raid5") lead the group:
PARTY_LEADER_CHANGED, then GROUP_ROSTER_UPDATE for the new ranks. Stand-in:
the order of the two events is not verified against the client.
]]
function State.SetGroupLeader(unit)
	assert(Mock.groupSize > 0, "SetGroupLeader: the player is not in a group")
	local record = Find(CheckToken(unit))
	local prefix = Mock.inRaid and "raid" or "party"
	assert(record and (record == units.player or InGroup(record, prefix, Mock.inRaid and 40 or 4)),
		"SetGroupLeader: " .. unit .. " is not in the group")
	if record == leader then return end
	leader = record
	Fire("PARTY_LEADER_CHANGED")
	Fire("GROUP_ROSTER_UPDATE")
end

-- Group invites ------------------------------------------------------------------

-- Blizzard_StaticPopup_Game's PARTY_INVITE dialog. The mock loads only that
-- addon's dialog frames, not its definitions, so this copies the fields the
-- invite flow needs; the decline lock and the sound are left out.
local function PartyInviteDialog() return {
	text = "%s",
	button1 = ACCEPT,
	button2 = DECLINE,
	OnShow = function(dialog) dialog.inviteAccepted = nil end,
	OnAccept = function(dialog)
		AcceptGroup()
		dialog.inviteAccepted = 1
	end,
	OnCancel = function() DeclineGroup() end,
	OnHide = function(dialog)
		if not dialog.inviteAccepted then
			DeclineGroup()
			dialog:Hide()
		end
	end,
	timeout = StaticPopupTimeoutSec,
	whileDead = 1,
} end

local function AnswerInvite(answer)
	local incoming = invites.incoming
	if incoming and incoming.answer == nil then incoming.answer = answer end
end

--[[
`name` invites the player to a group: the PARTY_INVITE popup shows
INVITATION with the name, as Blizzard's handler does, then
PARTY_INVITE_REQUEST fires with { name, isTank, isHealer, isDamage,
isNativeRealm, isCrossShard, allowMultipleRoles, inviterGUID,
questSessionActive }. `fields` set any of them; the flags default to false.
The docs call the fifth value isNativeRealm, but Blizzard's handler reads it
as "cross realm" and then shows INVITATION_XREALM. AcceptGroup and
DeclineGroup answer the invite and fire nothing: join with State.SetGroup.
]]
function State.RequestInvite(name, fields)
	assert(type(name) == "string", "RequestInvite(name, fields?)")
	fields = fields or {}
	local function Flag(key) return fields[key] == true end
	invites.incoming = { name = name }
	if not StaticPopupDialogs.PARTY_INVITE then StaticPopupDialogs.PARTY_INVITE = PartyInviteDialog() end
	StaticPopup_Show("PARTY_INVITE", string.format(Flag("isNativeRealm") and INVITATION_XREALM or INVITATION, name))
	local guid = fields.inviterGUID
	if guid == nil then
		nextGuid = nextGuid + 1
		guid = string.format("Player-1-%08X", nextGuid)
	end
	Fire("PARTY_INVITE_REQUEST", name, Flag("isTank"), Flag("isHealer"), Flag("isDamage"), Flag("isNativeRealm"),
		Flag("isCrossShard"), Flag("allowMultipleRoles"), guid, Flag("questSessionActive"))
end

-- The inviter takes the invite back, or it times out: the popup hides and
-- PARTY_INVITE_CANCEL fires.
function State.CancelInvite()
	AnswerInvite("canceled")
	StaticPopup_Hide("PARTY_INVITE")
	Fire("PARTY_INVITE_CANCEL")
end

-- The invites for checks in specs: { sent = { name, ... } } with the names
-- C_PartyInfo.InviteUnit asked, in order, and `incoming`, the last invite
-- the player got: { name, answer = "accepted" | "declined" | "canceled" | nil }.
function State.GetInvites()
	return Copy(invites)
end

-- Presets ----------------------------------------------------------------------

local function Member(name, class, role, powerType, power)
	return { name = name, realm = "TestRealm", class = class, role = role, powerType = powerType,
		power = power, powerMax = power, health = 4000, healthMax = 4000 }
end

local PARTY = {
	Member("Tankard", "WARRIOR", "TANK", "RAGE", 100),
	Member("Mendwell", "PRIEST", "HEALER", "MANA", 5000),
	Member("Pyra", "MAGE", "DAMAGER", "MANA", 5000),
	Member("Shiv", "ROGUE", "DAMAGER", "ENERGY", 100),
}

local RAID_CLASSES = { { "WARRIOR", "TANK", "RAGE", 100 }, { "PALADIN", "HEALER", "MANA", 5000 },
	{ "HUNTER", "DAMAGER", "MANA", 5000 }, { "ROGUE", "DAMAGER", "ENERGY", 100 }, { "PRIEST", "HEALER", "MANA", 5000 },
	{ "SHAMAN", "DAMAGER", "MANA", 5000 }, { "MAGE", "DAMAGER", "MANA", 5000 }, { "WARLOCK", "DAMAGER", "MANA", 5000 },
	{ "DRUID", "HEALER", "MANA", 5000 } }

local function SoloPlayer()
	State.SetUnit("player", { name = "Tester", realm = "TestRealm", class = "WARRIOR", race = "Human", level = 60,
		role = "DAMAGER", health = 4000, healthMax = 4000, powerType = "RAGE", power = 0, powerMax = 100 })
end

-- Named scenarios. Each starts from State.Clear() and builds through the
-- setters, so the addon sees every event.
State.PRESETS = {
	-- The player alone, out of combat, without a target.
	solo = function()
		SoloPlayer()
	end,
	-- A party of five in combat with a boss as the target.
	party = function()
		SoloPlayer()
		State.SetGroup({ members = PARTY })
		State.SetBoss(1, { name = "Boss", isPlayer = false, level = 63, classification = "worldboss", reaction = 2,
			canAttack = true, health = 500000, healthMax = 500000, powerType = "MANA", power = 0, powerMax = 0 })
		State.SetTarget("boss1")
		State.SetCombat(true)
	end,
	-- A raid of twenty, out of combat, four subgroups of five.
	raid = function()
		SoloPlayer()
		local members = {}
		for index = 1, 19 do
			local class = RAID_CLASSES[(index - 1) % #RAID_CLASSES + 1]
			members[index] = Member("Raider" .. (index + 1), class[1], class[2], class[3], class[4])
		end
		State.SetGroup({ raid = true, members = members })
	end,
}

function State.Preset(name)
	local preset = assert(State.PRESETS[name], "unknown preset " .. tostring(name))
	State.Clear()
	preset()
end

-- Drops every unit but the player and the sample unit, leaves the group and
-- combat, without firing events. Only units a scenario sets exist after it.
function State.Clear()
	units = { player = Own("player") }
	units.player.auras, units.player.cast, units.player.channel, units.player.inCombat = {}, nil, nil, false
	fallback = nil
	Mock.inCombat, Mock.inRaid, Mock.inParty, Mock.groupSize, Mock.raidSubgroups = false, false, false, 0, {}
	leader = nil
	if units.player.level == nil then units.player.level = Mock.level end
end

-- The unit record behind a token, for specs (nil when there is none).
function State.Get(unit)
	return Find(unit)
end

-- Readers ----------------------------------------------------------------------

local function Number(unit, key)
	local record = Find(unit)
	return record and record[key] or 0
end

local function Percent(current, maximum, curve)
	local fraction = maximum > 0 and current / maximum or 0
	if curve then return curve:Evaluate(Hide(fraction)) end
	return Hide(fraction * 100)
end

local function CastInfo(cast)
	if not cast then return nil end
	return cast.name, cast.name, cast.icon, cast.startMs, cast.endMs, false, cast.castID, cast.notInterruptible,
		cast.spellId, nil, 0
end

local function ChannelInfo(channel)
	if not channel then return nil end
	return channel.name, channel.name, channel.icon, channel.startMs, channel.endMs, false, channel.notInterruptible,
		channel.spellId, false, 0, nil
end

local function CastDuration(cast)
	local duration = C_DurationUtil.CreateDuration()
	if cast then duration:SetTimeFromStart(cast.startMs / 1000, (cast.endMs - cast.startMs) / 1000) end
	return duration
end

-- The client's unit functions, reading the state. Readers the snapshot marks
-- secret under unit restrictions hide their values.
local function InstallReaders()
	_G.UnitExists = function(unit) return Find(unit) ~= nil end
	_G.UnitIsVisible = function(unit) return Find(unit) ~= nil end
	_G.UnitIsUnit = function(a, b)
		local first = Find(a)
		return Hide(first ~= nil and first == Find(b))
	end
	-- Mock.guids[unit] overrides, returned as given.
	_G.UnitGUID = function(unit)
		if Mock.guids[unit] ~= nil then return Mock.guids[unit] end
		local record = Find(unit)
		return record and Hide(record.guid)
	end
	-- Forever's client returns a character's surname second (Camelot's
	-- NameUtil); units without one return their realm, as other clients do.
	_G.UnitName = function(unit)
		local record = Find(unit)
		if record then return HideAll(record.name, record.surname or record.realm) end
	end
	_G.UnitNameUnmodified = _G.UnitName
	_G.UnitClass = function(unit)
		local record = Find(unit)
		if record then return HideAll(ClassInfo(record.class)) end
	end
	_G.UnitClassBase = function(unit)
		local record = Find(unit)
		if record then
			local _, classFile, classID = ClassInfo(record.class)
			return HideAll(classFile, classID)
		end
	end
	_G.UnitRace = function(unit)
		local record = Find(unit)
		if record then return HideAll(record.race, record.race, RACES[record.race]) end
	end
	-- 2 (male) unless the record says otherwise.
	_G.UnitSex = function(unit)
		local record = Find(unit)
		if record then return Hide(record.sex or 2) end
	end
	_G.UnitCreatureType = function(unit)
		local record = Find(unit)
		if record and record.creatureType then return Hide(record.creatureType) end
	end
	-- Mock.level stands in for the plain sample's level.
	_G.UnitLevel = function(unit)
		local record = Find(unit)
		if not record then return 0 end
		return record.level or Mock.level
	end
	_G.UnitIsPlayer = function(unit)
		local record = Find(unit)
		return record ~= nil and record.isPlayer == true
	end
	_G.UnitIsConnected = function(unit)
		local record = Find(unit)
		return record ~= nil and record.connected == true
	end
	-- Mock.dead, Mock.ghosts and Mock.attackable[unit] override the state.
	_G.UnitIsDead = function(unit)
		local record = Find(unit)
		return Mock.dead[unit] or (record and record.dead) or false
	end
	_G.UnitIsGhost = function(unit)
		local record = Find(unit)
		return Mock.ghosts[unit] or (record and record.ghost) or false
	end
	_G.UnitIsDeadOrGhost = function(unit) return UnitIsDead(unit) or UnitIsGhost(unit) end
	_G.UnitCanAttack = function(_, unit)
		local record = Find(unit)
		return Mock.attackable[unit] or (record and record.canAttack) or false
	end
	_G.UnitReaction = function(unit, other)
		local record = Find(unit == "player" and other or unit)
		return record and record.reaction
	end
	_G.UnitClassification = function(unit)
		local record = Find(unit)
		return record and record.classification
	end
	_G.UnitAffectingCombat = function(unit)
		local record = Find(unit)
		return record ~= nil and record.inCombat == true
	end
	_G.UnitGroupRolesAssigned = function(unit)
		local record = Find(unit or "player")
		return Hide(record and record.role or "NONE")
	end
	_G.UnitGroupRolesAssignedEnum = function(unit)
		if Mock.assignedRole ~= State.ROLE_FROM_STATE then return Mock.assignedRole end
		local record = Find(unit or "player")
		local role = record and ROLES[record.role]
		return Hide(role and Enum.LFGRole[role])
	end
	_G.UnitInParty = function(unit)
		local record = Find(unit or "player")
		return record ~= nil and Mock.inParty and (record == units.player or InGroup(record, "party", 4) ~= nil)
	end
	-- Records the invite: answer it with State.SetGroup.
	_G.C_PartyInfo = _G.C_PartyInfo or {}
	C_PartyInfo.InviteUnit = function(targetName)
		invites.sent[#invites.sent + 1] = targetName
	end
	-- Answer the invite State.RequestInvite made; without one they do nothing.
	_G.AcceptGroup = function() AnswerInvite("accepted") end
	_G.DeclineGroup = function() AnswerInvite("declined") end
	_G.UnitIsGroupLeader = function(unit)
		local record = Find(unit)
		return Hide(record ~= nil and record == leader)
	end
	_G.UnitInRaid = function(unit)
		local record = Find(unit or "player")
		if record and Mock.inRaid then return Hide(InGroup(record, "raid", 40)) end
	end

	_G.UnitHealth = function(unit) return Hide(Number(unit, "health")) end
	_G.UnitHealthMax = function(unit) return Hide(Number(unit, "healthMax")) end
	_G.UnitHealthMissing = function(unit) return Hide(Number(unit, "healthMax") - Number(unit, "health")) end
	_G.UnitHealthPercent = function(unit, _, curve)
		return Percent(Number(unit, "health"), Number(unit, "healthMax"), curve)
	end
	_G.UnitGetIncomingHeals = function(unit) return Hide(Number(unit, "incomingHeals")) end
	_G.UnitGetTotalAbsorbs = function(unit) return Hide(Number(unit, "absorb")) end
	_G.UnitGetTotalHealAbsorbs = function(unit) return Hide(Number(unit, "healAbsorb")) end
	_G.UnitPowerType = function(unit)
		local record = Find(unit)
		local token = record and record.powerType or "MANA"
		return PowerTypeID(token), token
	end
	-- A powerType other than the unit's own has none.
	local function Power(unit, powerType, key)
		local record = Find(unit)
		if not record or (powerType ~= nil and powerType ~= PowerTypeID(record.powerType)) then return 0 end
		return record[key]
	end
	_G.UnitPower = function(unit, powerType) return Hide(Power(unit, powerType, "power")) end
	_G.UnitPowerMax = function(unit, powerType) return Hide(Power(unit, powerType, "powerMax")) end
	_G.UnitPowerMissing = function(unit, powerType)
		return Hide(Power(unit, powerType, "powerMax") - Power(unit, powerType, "power"))
	end
	_G.UnitPowerPercent = function(unit, powerType, _, curve)
		return Percent(Power(unit, powerType, "power"), Power(unit, powerType, "powerMax"), curve)
	end

	_G.UnitCastingInfo = function(unit)
		local record = Find(unit)
		return HideAll(CastInfo(record and record.cast))
	end
	_G.UnitChannelInfo = function(unit)
		local record = Find(unit)
		return HideAll(ChannelInfo(record and record.channel))
	end
	_G.UnitCastingDuration = function(unit)
		local record = Find(unit)
		return CastDuration(record and record.cast)
	end
	_G.UnitChannelDuration = function(unit)
		local record = Find(unit)
		return CastDuration(record and record.channel)
	end

	-- Members' names come from the state; legacy specs that only set
	-- Mock.inRaid and Mock.groupSize get "Raider<index>".
	_G.GetRaidRosterInfo = function(index)
		if not Mock.inRaid or index > Mock.groupSize then return nil end
		local record = units["raid" .. index] or nil
		local subgroup = Mock.raidSubgroups[index] or math.ceil(index / 5)
		if not record then return "Raider" .. index, 0, subgroup end
		local className, classFile = ClassInfo(record.class)
		return record.name, record == leader and 2 or 0, subgroup, record.level, className, classFile, Mock.zone, record.connected,
			record.dead == true, nil, false, record.role
	end

	local auras = _G.C_UnitAuras
	auras.GetAuraDataByIndex = function(unit, index, filter)
		local aura = Filtered(unit, filter)[index]
		return aura and AuraOut(aura)
	end
	auras.GetBuffDataByIndex = function(unit, index, filter)
		return auras.GetAuraDataByIndex(unit, index, "HELPFUL|" .. (filter or ""))
	end
	auras.GetDebuffDataByIndex = function(unit, index, filter)
		return auras.GetAuraDataByIndex(unit, index, "HARMFUL|" .. (filter or ""))
	end
	auras.GetAuraDataByAuraInstanceID = function(unit, auraInstanceID)
		local aura = FindAura(Find(unit), auraInstanceID)
		return aura and AuraOut(aura)
	end
	local function BySpell(unit, key, value, filter)
		local record = Find(unit)
		for _, aura in ipairs(record and record.auras or {}) do
			if aura[key] == value and (not filter or Matches(aura, filter)) then return AuraOut(aura) end
		end
	end
	auras.GetAuraDataBySpellName = function(unit, name, filter) return BySpell(unit, "name", name, filter) end
	auras.GetUnitAuraBySpellID = function(unit, spellID) return BySpell(unit, "spellId", spellID) end
	auras.GetPlayerAuraBySpellID = function(spellID) return BySpell("player", "spellId", spellID) end
	auras.GetUnitAuras = function(unit, filter, maxCount)
		local list = {}
		for index, aura in ipairs(Filtered(unit, filter, maxCount)) do list[index] = AuraOut(aura) end
		return list
	end
	auras.GetUnitAuraInstanceIDs = function(unit, filter, maxCount)
		local ids = {}
		for index, aura in ipairs(Filtered(unit, filter, maxCount)) do ids[index] = aura.auraInstanceID end
		return ids
	end
	auras.IsAuraFilteredOutByInstanceID = function(unit, auraInstanceID, filter)
		local aura = FindAura(Find(unit), auraInstanceID)
		return not (aura and Matches(aura, filter))
	end
	-- Aura tooltip data: the aura's name in white, then its description
	-- (aura.description, else Mock.spells[spellId].description). Stand-in:
	-- the client also shows the time left and lines from the spell's data.
	local function AuraTooltip(aura)
		if not aura then return nil end
		local lines = { { type = Enum.TooltipDataLineType.None, leftText = aura.name, leftColor = HIGHLIGHT_FONT_COLOR } }
		local spell = Mock.spells[aura.spellId]
		local description = aura.description or spell and spell.description
		if description then
			lines[2] = { type = Enum.TooltipDataLineType.None, leftText = description, leftColor = NORMAL_FONT_COLOR,
				wrapText = true }
		end
		return { type = Enum.TooltipDataType.UnitAura, id = aura.spellId, lines = lines }
	end
	-- The buff and debuff getters add their kind to the filter; the aura
	-- getters by instance ID take any aura without a filter.
	local function Kind(kind, filter) return kind and kind .. "|" .. (filter or "") or filter end
	local function ByID(kind)
		return function(unit, auraInstanceID, filter)
			local aura = FindAura(Find(unit), auraInstanceID)
			filter = Kind(kind, filter)
			if aura and (not filter or Matches(aura, filter)) then return AuraTooltip(aura) end
		end
	end
	local function ByIndex(kind)
		return function(unit, index, filter) return AuraTooltip(Filtered(unit, Kind(kind, filter))[index]) end
	end
	_G.C_TooltipInfo = {
		GetUnitAura = ByIndex(), GetUnitBuff = ByIndex("HELPFUL"), GetUnitDebuff = ByIndex("HARMFUL"),
		GetUnitAuraByAuraInstanceID = ByID(), GetUnitBuffByAuraInstanceID = ByID("HELPFUL"),
		GetUnitDebuffByAuraInstanceID = ByID("HARMFUL"),
	}
	auras.GetAuraDuration = function(unit, auraInstanceID)
		local duration = C_DurationUtil.CreateDuration()
		local aura = FindAura(Find(unit), auraInstanceID)
		if aura and aura.duration > 0 then duration:SetTimeFromStart(aura.expirationTime - aura.duration, aura.duration) end
		return duration
	end
end

-- Resets the state for `mock` (Mock.Install, Mock.InstallUI): only the
-- player and the `sample` unit every unset token copies, readers hiding
-- their values when `isRestricted`. A sample without a level reads Mock.level.
function State.Install(mock, sample, isRestricted)
	Mock, restricted = mock, isRestricted == true
	nextGuid, nextAuraID, nextCastID = 1, 0, 0
	fallback = Copy(DEFAULTS)
	for key, value in pairs(Copy(sample)) do fallback[key] = value end
	fallback.auras = {}
	if sample.level == nil then fallback.level = nil end
	units = { player = Copy(fallback) }
	leader, invites = nil, { sent = {} }
	InstallReaders()
end

return State
