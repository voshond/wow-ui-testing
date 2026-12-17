-- Unit frames driven only by the client's events: each event updates the
-- part of the frame it is about, from the unit and aura API.
local _, ns = ...

local MAX_AURAS = 4
local UNITS = { "player", "target", "focus", "pet", "boss1", "party1", "party2", "party3", "party4" }
for index = 1, 40 do UNITS[#UNITS + 1] = "raid" .. index end

ns.frames, ns.events, ns.castResults, ns.auraUpdates = {}, {}, {}, {}

local function Text(parent)
	local text = parent:CreateFontString(nil, "OVERLAY")
	text:SetFontObject(GameFontNormal)
	return text
end

local function Bar(parent)
	local bar = CreateFrame("StatusBar", nil, parent)
	bar:SetMinMaxValues(0, 1)
	bar:SetValue(0)
	return bar
end

local function NewUnitFrame(unit)
	local frame = CreateFrame("Frame", nil, UIParent)
	frame.unit = unit
	frame.name = Text(frame)
	frame.health, frame.power, frame.absorb = Bar(frame), Bar(frame), Bar(frame)
	frame.cast = Bar(frame)
	frame.cast.text = Text(frame.cast)
	frame.cast:Hide()
	frame.dead = frame:CreateTexture(nil, "OVERLAY")
	frame.auras = {}
	for index = 1, MAX_AURAS do
		frame.auras[index] = frame:CreateTexture(nil, "OVERLAY")
		frame.auras[index]:Hide()
	end
	return frame
end

for _, unit in ipairs(UNITS) do ns.frames[unit] = NewUnitFrame(unit) end
ns.combat = UIParent:CreateTexture(nil, "OVERLAY")
ns.combat:Hide()
ns.group = Text(UIParent)

local function UpdateName(frame)
	frame.name:SetText(UnitName(frame.unit))
end

local function UpdateHealth(frame)
	frame.health:SetMinMaxValues(0, UnitHealthMax(frame.unit))
	frame.health:SetValue(UnitHealth(frame.unit))
	frame.dead:SetShown(UnitIsDeadOrGhost(frame.unit))
end

local function UpdatePower(frame)
	frame.power:SetMinMaxValues(0, UnitPowerMax(frame.unit))
	frame.power:SetValue(UnitPower(frame.unit))
	local _, token = UnitPowerType(frame.unit)
	frame.power.token = token
end

local function UpdateAbsorb(frame)
	frame.absorb:SetMinMaxValues(0, UnitHealthMax(frame.unit))
	frame.absorb:SetValue(UnitGetTotalAbsorbs(frame.unit))
end

-- Buffs first, then debuffs, up to MAX_AURAS icons.
local function UpdateAuras(frame)
	local shown = 0
	for _, filter in ipairs({ "HELPFUL", "HARMFUL" }) do
		local index = 1
		local aura = C_UnitAuras.GetAuraDataByIndex(frame.unit, index, filter)
		while aura and shown < MAX_AURAS do
			shown = shown + 1
			frame.auras[shown]:SetTexture(aura.icon)
			frame.auras[shown]:Show()
			index = index + 1
			aura = C_UnitAuras.GetAuraDataByIndex(frame.unit, index, filter)
		end
	end
	for index = shown + 1, MAX_AURAS do frame.auras[index]:Hide() end
end

local function UpdateCast(frame)
	local name, _, _, startMs, endMs = UnitCastingInfo(frame.unit)
	if not name then name, _, _, startMs, endMs = UnitChannelInfo(frame.unit) end
	if name then
		frame.cast:SetMinMaxValues(startMs, endMs)
		frame.cast.text:SetText(name)
		frame.cast:Show()
	else
		frame.cast:Hide()
	end
end

-- Whole frame: shown while its unit exists.
local function UpdateFrame(frame)
	local exists = UnitExists(frame.unit)
	frame:SetShown(exists)
	if not exists then return end
	UpdateName(frame)
	UpdateHealth(frame)
	UpdatePower(frame)
	UpdateAbsorb(frame)
	UpdateAuras(frame)
	UpdateCast(frame)
end

local function UpdateGroup()
	if IsInRaid() then ns.group:SetText("raid " .. GetNumGroupMembers())
	elseif IsInGroup() then ns.group:SetText("party " .. GetNumGroupMembers())
	else ns.group:SetText("solo") end
	for _, frame in pairs(ns.frames) do
		if frame.unit:find("^party") or frame.unit:find("^raid") then UpdateFrame(frame) end
	end
end

local UNIT_EVENTS = {
	UNIT_NAME_UPDATE = UpdateName,
	UNIT_HEALTH = UpdateHealth,
	UNIT_MAXHEALTH = UpdateHealth,
	UNIT_FLAGS = UpdateHealth,
	UNIT_POWER_UPDATE = UpdatePower,
	UNIT_MAXPOWER = UpdatePower,
	UNIT_DISPLAYPOWER = UpdatePower,
	UNIT_ABSORB_AMOUNT_CHANGED = UpdateAbsorb,
	UNIT_HEAL_ABSORB_AMOUNT_CHANGED = UpdateAbsorb,
	UNIT_HEAL_PREDICTION = UpdateAbsorb,
	UNIT_AURA = UpdateAuras,
	UNIT_SPELLCAST_START = UpdateCast,
	UNIT_SPELLCAST_STOP = UpdateCast,
	UNIT_SPELLCAST_CHANNEL_START = UpdateCast,
	UNIT_SPELLCAST_CHANNEL_STOP = UpdateCast,
	UNIT_CONNECTION = UpdateFrame,
	UNIT_LEVEL = UpdateFrame,
	UNIT_FACTION = UpdateFrame,
}

local CAST_RESULTS = { UNIT_SPELLCAST_SUCCEEDED = true, UNIT_SPELLCAST_INTERRUPTED = true,
	UNIT_SPELLCAST_FAILED = true }

local events = CreateFrame("Frame")
for event in pairs(UNIT_EVENTS) do events:RegisterEvent(event) end
for event in pairs(CAST_RESULTS) do events:RegisterEvent(event) end
for _, event in ipairs({ "PLAYER_LOGIN", "PLAYER_REGEN_DISABLED", "PLAYER_REGEN_ENABLED", "PLAYER_TARGET_CHANGED",
	"PLAYER_FOCUS_CHANGED", "UNIT_PET", "INSTANCE_ENCOUNTER_ENGAGE_UNIT", "GROUP_ROSTER_UPDATE", "UNIT_TARGET", "PLAYER_ROLES_ASSIGNED" }) do
	events:RegisterEvent(event)
end

events:SetScript("OnEvent", function(_, event, unit, ...)
	ns.events[#ns.events + 1] = { event, unit, ... }
	local frame = type(unit) == "string" and ns.frames[unit]
	if UNIT_EVENTS[event] then
		if frame then UNIT_EVENTS[event](frame) end
		if event == "UNIT_AURA" then ns.auraUpdates[unit] = ... end
	elseif CAST_RESULTS[event] then
		ns.castResults[unit] = event
	elseif event == "PLAYER_REGEN_DISABLED" then
		ns.combat:Show()
		ns.lockedOnEnter = InCombatLockdown()
	elseif event == "PLAYER_REGEN_ENABLED" then
		ns.combat:Hide()
		ns.lockedOnLeave = InCombatLockdown()
	elseif event == "PLAYER_TARGET_CHANGED" then
		UpdateFrame(ns.frames.target)
	elseif event == "PLAYER_FOCUS_CHANGED" then
		UpdateFrame(ns.frames.focus)
	elseif event == "UNIT_PET" and unit == "player" then
		UpdateFrame(ns.frames.pet)
	elseif event == "INSTANCE_ENCOUNTER_ENGAGE_UNIT" then
		UpdateFrame(ns.frames.boss1)
	elseif event == "GROUP_ROSTER_UPDATE" then
		UpdateGroup()
	elseif event == "PLAYER_LOGIN" then
		for _, each in pairs(ns.frames) do UpdateFrame(each) end
		UpdateGroup()
	end
end)
