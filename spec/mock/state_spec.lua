local Helpers = require("spec.mock.helpers")
local Mock, Loader = Helpers.Mock, Helpers.Loader
local State = require("wowmock.state")

local TOC = "spec/fixtures/addon/StateAddon/StateAddon.toc"

describe("wowmock state setters", function()
	local ns, mark

	-- The events the addon saw since the last call, as "EVENT unit" strings.
	local function Seen()
		local seen = {}
		for index = mark + 1, #ns.events do
			local event = ns.events[index]
			seen[#seen + 1] = event[2] and event[1] .. " " .. tostring(event[2]) or event[1]
		end
		mark = #ns.events
		return seen
	end

	local function Bar(bar) return bar.__state.value, bar.__state.max end

	local function Load(restricted)
		Mock.Install()
		if restricted then Mock.InstallUI() end
		ns = Loader.LoadToc(TOC, "StateAddon")
		State.Preset("solo")
		Mock.FireEvent("PLAYER_LOGIN")
		mark = #ns.events
	end

	before_each(function() Load(false) end)

	it("sets health and fires UNIT_MAXHEALTH and UNIT_HEALTH", function()
		State.SetHealth("player", 1500, 5000)
		assert.same({ "UNIT_MAXHEALTH player", "UNIT_HEALTH player" }, Seen())
		assert.same({ 1500, 5000 }, { Bar(ns.frames.player.health) })
		State.SetHealth("player", 2000)
		assert.same({ "UNIT_HEALTH player" }, Seen())
		assert.equals(3000, UnitHealthMissing("player"))
		assert.equals(40, UnitHealthPercent("player"))
	end)

	it("sets power and its type", function()
		State.SetPower("player", 300, 1000, "MANA")
		assert.same({ "UNIT_DISPLAYPOWER player", "UNIT_MAXPOWER player", "UNIT_POWER_UPDATE player" }, Seen())
		assert.same({ 300, 1000 }, { Bar(ns.frames.player.power) })
		assert.equals("MANA", ns.frames.player.power.token)
		assert.same({ Enum.PowerType.Mana, "MANA" }, { UnitPowerType("player") })
		assert.equals(0, UnitPower("player", Enum.PowerType.Rage))
	end)

	it("sets absorbs, heal absorbs and incoming heals", function()
		State.SetAbsorbs("player", { absorb = 800, healAbsorb = 200, incomingHeals = 400 })
		assert.same({ "UNIT_ABSORB_AMOUNT_CHANGED player", "UNIT_HEAL_ABSORB_AMOUNT_CHANGED player",
			"UNIT_HEAL_PREDICTION player" }, Seen())
		assert.equals(800, (Bar(ns.frames.player.absorb)))
		assert.same({ 800, 200, 400 }, { UnitGetTotalAbsorbs("player"), UnitGetTotalHealAbsorbs("player"),
			UnitGetIncomingHeals("player") })
	end)

	it("adds, updates and removes auras with the client's UNIT_AURA payloads", function()
		local renew = State.AddAura("player", { name = "Renew", spellId = 139, icon = 135953, duration = 15,
			sourceUnit = "player" })
		local poison = State.AddAura("player", { name = "Poison", spellId = 744, icon = 136016, isHarmful = true,
			dispelName = "Poison" })
		assert.same({ "UNIT_AURA player", "UNIT_AURA player" }, Seen())
		assert.equals("Renew", ns.events[#ns.events - 1][3].addedAuras[1].name)
		assert.equals(135953, ns.frames.player.auras[1].__state.texture)
		assert.equals(136016, ns.frames.player.auras[2].__state.texture)
		assert.is_false(ns.frames.player.auras[3].__state.shown)

		local aura = C_UnitAuras.GetAuraDataByIndex("player", 1, "HARMFUL")
		assert.same({ "Poison", true, false, poison }, { aura.name, aura.isHarmful, aura.isHelpful, aura.auraInstanceID })
		assert.equals(Mock.time + 15, C_UnitAuras.GetPlayerAuraBySpellID(139).expirationTime)
		assert.equals(1, #C_UnitAuras.GetUnitAuras("player", "HELPFUL|PLAYER"))
		assert.is_true(C_UnitAuras.IsAuraFilteredOutByInstanceID("player", poison, "HELPFUL"))

		State.UpdateAura("player", renew, { applications = 2 })
		assert.same({ renew }, ns.auraUpdates.player.updatedAuraInstanceIDs)
		assert.equals(2, C_UnitAuras.GetAuraDataByAuraInstanceID("player", renew).applications)
		State.RemoveAura("player", renew)
		assert.same({ renew }, ns.auraUpdates.player.removedAuraInstanceIDs)
		assert.equals(136016, ns.frames.player.auras[1].__state.texture)
		assert.is_false(ns.frames.player.auras[2].__state.shown)
		State.ClearAuras("player")
		assert.is_true(ns.auraUpdates.player.isFullUpdate)
		assert.is_false(ns.frames.player.auras[1].__state.shown)
	end)

	it("starts and stops casts and channels", function()
		State.SetTarget({ name = "Caster", isPlayer = false, reaction = 2 })
		Seen()
		local castID = State.StartCast("target", { name = "Fireball", spellId = 133, duration = 3 })
		assert.same({ "UNIT_SPELLCAST_START target" }, Seen())
		local cast = ns.frames.target.cast
		assert.is_true(cast.__state.shown)
		assert.equals("Fireball", cast.text.__state.text)
		assert.same({ Mock.time * 1000, Mock.time * 1000 + 3000 }, { cast.__state.min, cast.__state.max })
		assert.equals(castID, select(7, UnitCastingInfo("target")))
		assert.equals(133, select(9, UnitCastingInfo("target")))

		State.StopCast("target")
		assert.same({ "UNIT_SPELLCAST_STOP target", "UNIT_SPELLCAST_SUCCEEDED target" }, Seen())
		assert.is_false(cast.__state.shown)
		assert.is_nil(UnitCastingInfo("target"))

		State.StartCast("target", { name = "Drain Life", spellId = 689, duration = 5, channel = true })
		assert.equals("Drain Life", (UnitChannelInfo("target")))
		State.StopCast("target", "interrupted")
		assert.same({ "UNIT_SPELLCAST_CHANNEL_START target", "UNIT_SPELLCAST_CHANNEL_STOP target",
			"UNIT_SPELLCAST_INTERRUPTED target" }, Seen())
		assert.equals("UNIT_SPELLCAST_INTERRUPTED", ns.castResults.target)
	end)

	it("enters combat after PLAYER_REGEN_DISABLED and leaves it before PLAYER_REGEN_ENABLED", function()
		State.SetCombat(true)
		assert.same({ "PLAYER_REGEN_DISABLED", "UNIT_FLAGS player" }, Seen())
		assert.is_false(ns.lockedOnEnter)
		assert.is_true(InCombatLockdown())
		assert.is_true(UnitAffectingCombat("player"))
		assert.is_true(ns.combat.__state.shown)
		State.SetCombat(true)
		assert.same({}, Seen())
		State.SetCombat(false)
		assert.same({ "UNIT_FLAGS player", "PLAYER_REGEN_ENABLED" }, Seen())
		assert.is_false(ns.lockedOnLeave)
		assert.is_false(ns.combat.__state.shown)
	end)

	it("changes the target, and a target that is a group member gets that member's events", function()
		assert.is_false(ns.frames.target.__state.shown)
		State.SetTarget({ name = "Wolf", isPlayer = false, reaction = 2, canAttack = true, health = 300,
			healthMax = 300 })
		assert.same({ "PLAYER_TARGET_CHANGED", "UNIT_TARGET player" }, Seen())
		assert.is_true(ns.frames.target.__state.shown)
		assert.equals("Wolf", ns.frames.target.name.__state.text)
		assert.is_true(UnitCanAttack("player", "target"))

		State.SetGroup({ members = { { name = "Mendwell", class = "PRIEST" } } })
		State.SetTarget("party1")
		Seen()
		assert.is_true(UnitIsUnit("target", "party1"))
		State.SetHealth("party1", 10, 2000)
		assert.same({ "UNIT_MAXHEALTH party1", "UNIT_MAXHEALTH target", "UNIT_HEALTH party1", "UNIT_HEALTH target" },
			Seen())
		assert.equals(10, (Bar(ns.frames.target.health)))

		State.SetTarget(nil)
		assert.is_false(UnitExists("target"))
		assert.is_false(ns.frames.target.__state.shown)
	end)

	it("sets focus, pet and boss units", function()
		State.SetFocus({ name = "Sheep", isPlayer = false })
		State.SetPet({ name = "Wolfie", isPlayer = false })
		State.SetBoss(1, { name = "Boss", isPlayer = false, classification = "worldboss" })
		assert.same({ "PLAYER_FOCUS_CHANGED", "UNIT_PET player", "INSTANCE_ENCOUNTER_ENGAGE_UNIT" }, Seen())
		assert.equals("Sheep", ns.frames.focus.name.__state.text)
		assert.equals("Wolfie", ns.frames.pet.name.__state.text)
		assert.equals("Boss", ns.frames.boss1.name.__state.text)
		assert.equals("worldboss", UnitClassification("boss1"))
	end)

	it("sets unit fields and fires their events", function()
		State.SetUnit("player", { name = "Renamed", level = 61, role = "HEALER", class = "PRIEST" })
		assert.same({ "UNIT_NAME_UPDATE player", "UNIT_LEVEL player", "PLAYER_ROLES_ASSIGNED" }, Seen())
		assert.equals("Renamed", ns.frames.player.name.__state.text)
		assert.same({ "Priest", "PRIEST", 5 }, { UnitClass("player") })
		assert.equals("HEALER", UnitGroupRolesAssigned("player"))
		assert.equals(Enum.LFGRole.Healer, UnitGroupRolesAssignedEnum("player"))

		State.SetUnit("player", { dead = true, health = 0 })
		assert.same({ "UNIT_FLAGS player", "UNIT_HEALTH player" }, Seen())
		assert.is_true(ns.frames.player.dead.__state.shown)
		State.SetUnit("player", { inCombat = true })
		assert.is_true(InCombatLockdown())

		assert.has_error(function() State.SetUnit("player", { hp = 1 }) end, "SetUnit: unknown field hp")
		assert.has_error(function() State.SetHealth("party9", 1) end, "not a unit token: party9")
	end)

	it("sets a party and leaves it", function()
		State.SetGroup({ members = { { name = "Tankard", class = "WARRIOR", role = "TANK" },
			{ name = "Pyra", class = "MAGE" } } })
		assert.same({ "GROUP_ROSTER_UPDATE" }, Seen())
		assert.equals("party 3", ns.group.__state.text)
		assert.is_true(ns.frames.party2.__state.shown)
		assert.equals("Pyra", ns.frames.party2.name.__state.text)
		assert.is_false(ns.frames.party3.__state.shown)
		assert.is_true(UnitInParty("party1"))
		State.SetGroup(nil)
		assert.equals("solo", ns.group.__state.text)
		assert.is_false(ns.frames.party1.__state.shown)
		assert.is_false(IsInGroup())
	end)

	it("has a party preset in combat against a boss", function()
		State.Preset("party")
		assert.equals("party 5", ns.group.__state.text)
		assert.is_true(InCombatLockdown())
		assert.is_true(UnitIsUnit("target", "boss1"))
		assert.equals("Boss", ns.frames.target.name.__state.text)
		assert.equals("Shiv", ns.frames.party4.name.__state.text)
		assert.equals("ENERGY", ns.frames.party4.power.token)
	end)

	it("has a raid preset of twenty with the player as raid1", function()
		State.Preset("raid")
		assert.equals("raid 20", ns.group.__state.text)
		assert.is_true(UnitIsUnit("raid1", "player"))
		assert.is_true(ns.frames.raid20.__state.shown)
		assert.is_false(ns.frames.raid21.__state.shown)
		assert.equals("Raider20", ns.frames.raid20.name.__state.text)
		local name, rank, subgroup, _, _, classFile = GetRaidRosterInfo(7)
		assert.same({ "Raider7", 0, 2, "SHAMAN" }, { name, rank, subgroup, classFile })
		assert.equals(4, UnitInRaid("raid4"))
		Seen()
		State.SetHealth("player", 1)
		assert.same({ "UNIT_HEALTH player", "UNIT_HEALTH raid1" }, Seen())
	end)

	it("returns secrets from the restricted client and keeps aura data secret when asked", function()
		Load(true)
		State.Preset("party")
		State.SetHealth("party1", 1200, 4000)
		local health = UnitHealth("party1")
		assert.is_true(Mock.IsSecret(health))
		assert.equals(1200, health.secretValue)
		assert.is_true(Mock.IsSecret((Bar(ns.frames.party1.health))))
		assert.is_true(Mock.IsSecret((UnitName("party1"))))
		assert.is_false(Mock.IsSecret(UnitExists("party1")))

		Mock.aurasSecret = true
		local id = State.AddAura("party1", { name = "Renew", spellId = 139 })
		local aura = C_UnitAuras.GetAuraDataByAuraInstanceID("party1", id)
		assert.equals(id, aura.auraInstanceID)
		assert.is_true(Mock.IsSecret(aura.name))
		assert.is_true(Mock.IsSecret(ns.frames.party1.auras[1].__state.texture))
	end)

	it("answers every token with the sample unit until a scenario clears it", function()
		Mock.Install()
		Mock.InstallUI()
		assert.is_true(UnitExists("party3"))
		assert.equals(500, UnitHealth("party3").secretValue)
		assert.equals("Fireball", UnitCastingInfo("party3").secretValue)
		assert.is_false(UnitIsUnit("party3", "party2").secretValue)
		State.Clear()
		assert.is_false(UnitExists("party3"))
		assert.is_true(UnitExists("player"))
	end)
end)
