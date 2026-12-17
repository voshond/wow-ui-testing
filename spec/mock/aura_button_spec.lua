local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock
local Blizzard = require("wowmock.blizzard")
local MockState = require("wowproof.adapters.mock_state")
local Layout = require("wowproof.layout")
local Paint = require("wowproof.paint")
local Quads = require("wowproof.quads")

local AURA_BUTTON_FILES = {
	"Blizzard_AuraContainerShared.lua", "Blizzard_AuraContainerUtil.lua",
	"Blizzard_AuraButton.lua", "Blizzard_AuraButton.xml", "Blizzard_AuraButtonTooltip.xml",
	"Blizzard_CustomAuraButton.lua", "Blizzard_CustomAuraButton.xml",
}

describe("wowmock Blizzard aura buttons", function()
	local adapter

	before_each(function()
		Mock.Install()
		Mock.InstallUI()
		Blizzard.Load("Blizzard_PrivateAurasUI", { files = { "Shared/PrivateAurasTooltip.lua" } })
		Blizzard.Load("Blizzard_SharedXMLGame", { files = { "Tooltip/TooltipDataHandler.lua" } })
		Blizzard.Load("Blizzard_GameTooltip", { files = { "GameTooltip.lua" } })
		Blizzard.Load("Blizzard_AuraContainer", { files = AURA_BUTTON_FILES })
		adapter = MockState({ objects = function() return Mock.objects end, globals = _G })
	end)

	-- A 32 by 32 CustomAuraButtonTemplate button with an icon and a cooldown.
	local function Button(parent)
		local button = CreateFrame("AuraButton", nil, parent or UIParent, "CustomAuraButtonTemplate")
		button:SetSize(32, 32)
		button:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)
		local icon = button:CreateTexture(nil, "ARTWORK")
		icon:SetAllPoints()
		local cooldown = CreateFrame("Cooldown", nil, button, "CooldownFrameTemplate")
		cooldown:SetAllPoints()
		cooldown:SetHideCountdownNumbers(true)
		return button, icon, cooldown
	end

	local function Aura(fields)
		local aura = { auraType = AuraContainerAuraDataType.Aura, auraInstanceID = 1, icon = 136243,
			duration = 20, expirationTime = GetTime() + 15, timeMod = 1 }
		for key, value in pairs(fields or {}) do aura[key] = value end
		return aura
	end

	it("builds the button from Blizzard's intrinsic and template with their mixins", function()
		local button = Button()
		assert.equals("Button", button:GetObjectType())
		assert.equals(CustomAuraButtonPrivateMixin.ApplyIcon, rawget(button, "ApplyIcon"))
		assert.equals("ANCHOR_BOTTOMLEFT", (button:GetTooltipAnchorPoint()))
		assert.same({}, button.dispelTypeTextures)
		assert.is_not_nil(button:GetAuraDuration())
	end)

	it("answers SetIcon, SetDurationCooldown and SetTooltipAnchorPoint with the real mixin", function()
		local button, icon, cooldown = Button()
		button:SetIcon(icon)
		button:SetDurationCooldown(cooldown)
		button:SetTooltipAnchorPoint("ANCHOR_BOTTOMRIGHT", 2, -3)
		assert.same({}, button.__calls)
		assert.equals(icon, (button:GetIcon()))
		assert.equals(cooldown, (button:GetDurationCooldown()))
		assert.same({ "ANCHOR_BOTTOMRIGHT", 2, -3 }, { button:GetTooltipAnchorPoint() })
		assert.is_true(cooldown:HasSecretAspect(Enum.SecretAspect.Cooldown))
		-- Without an aura the button shows the question mark and hides.
		assert.equals(QUESTION_MARK_ICON, icon:GetTexture())
		assert.is_false(button:IsShown())

		assert.has_error(function() button:SetTooltipAnchorPoint("TOPLEFT") end)
		assert.has_error(function() button:SetIcon(UIParent:CreateTexture()) end)
		assert.has_error(function() button:SetDurationCooldown(icon) end)
	end)

	it("shows an assigned aura's icon and duration, and clears them with the aura", function()
		local button, icon, cooldown = Button()
		button:SetIcon(icon)
		button:SetDurationCooldown(cooldown)
		button:SetAuraInstance("player", Aura())
		assert.is_true(button:IsShown())
		assert.equals(136243, icon:GetTexture())
		local info = adapter.Cooldown(cooldown)
		assert.same({ GetTime() - 5, 20 }, { info.start, info.duration })

		button:ClearAuraInstance()
		assert.is_false(button:IsShown())
		assert.is_nil(cooldown.__state.cooldown)
	end)

	it("draws the icon and the cooldown swipe in the proof", function()
		local button, icon, cooldown = Button()
		button:SetIcon(icon)
		button:SetDurationCooldown(cooldown)
		button:SetAuraInstance("player", Aura())
		local layout = Layout.New(adapter, { width = 400, height = 300 })
		adapter.Settle(layout)
		local quads = Paint.Render({
			adapter = adapter, root = button, layout = layout, pad = 0, context = Quads.Context, background = "#000000",
			image = function(file) if file == "136243" then return "Spell136243.png", 64, 64 end end,
		}).quads
		assert.equals("Spell136243.png", quads[1].image)
		assert.same({ 0, 0, 0, 32, 32, 0, 32, 32 }, quads[1].pos)
		-- A quarter has passed: the swipe fans over the other three quarters.
		local swipe = 0
		for index = 2, #quads do
			local quad = quads[index]
			if #quad.pos == 6 and quad.colors[1][4] > 0 then swipe = swipe + 1 end
		end
		assert.is_true(swipe >= 48, "swipe triangles: " .. swipe)
	end)

	it("shows Blizzard's aura tooltip with the unit's aura while the button is hovered", function()
		local renew = Mock.State.AddAura("player", { name = "Renew", spellId = 139, duration = 15 })
		Mock.spells[139] = { name = "Renew", description = "Heals the target over 15 sec." }
		local button, icon = Button()
		button:SetIcon(icon)
		button:SetAuraInstance("player", Aura({ auraInstanceID = renew }))
		local tooltip = AuraContainerUtil.GetDefaultTooltip()
		assert.equals("GameTooltip", tooltip:GetObjectType())
		assert.equals(GameTooltipDataMixin.SetUnitAuraByAuraInstanceID, tooltip.SetUnitAuraByAuraInstanceID)
		assert.is_false(tooltip:IsShown())

		Mock.SetHovered(button)
		assert.is_true(tooltip:IsShown())
		assert.is_true(tooltip:IsOwned(button))
		assert.equals("ANCHOR_BOTTOMLEFT", tooltip:GetAnchorType())
		assert.same({ "TOPRIGHT", button, "BOTTOMLEFT", 0, 0 }, { tooltip:GetPoint(1) })
		assert.equals(2, tooltip:NumLines())
		assert.equals("Renew", tooltip.TextLeft1:GetText())
		assert.same({ 1, 1, 1 }, { unpack(tooltip.TextLeft1.__state.textColor, 1, 3) })
		assert.equals("Heals the target over 15 sec.", tooltip.TextLeft2:GetText())
		assert.is_true(tooltip:GetWidth() > tooltip.TextLeft2:GetStringWidth())

		Mock.SetHovered(button, false)
		assert.is_false(tooltip:IsShown())
		assert.is_nil(tooltip:GetOwner())
	end)

	it("keeps the tooltip hidden for an aura the unit does not have", function()
		local button = Button()
		button:SetAuraInstance("player", Aura({ auraInstanceID = 42 }))
		Mock.SetHovered(button)
		assert.is_false(AuraContainerUtil.GetDefaultTooltip():IsShown())
	end)

	it("lets a native aura container's buttons use the template once it is loaded", function()
		local container = CreateFrame("AuraContainer", nil, UIParent, "CustomAuraContainerTemplate")
		local made
		container:AddAuraGroup("buffs", "HELPFUL", { initializeFrame = function(button) made = made or button end })
		assert.equals(CustomAuraButtonPrivateMixin.ApplyIcon, rawget(made, "ApplyIcon"))
		local icon = made:CreateTexture()
		made:SetIcon(icon)
		assert.same({}, made.__calls)
	end)

	describe("container assigning the unit's auras", function()
		local State = Mock.State
		local container

		-- A container whose groups give each button an icon and a cooldown.
		local function Container(unit)
			container = CreateFrame("AuraContainer", nil, UIParent, "CustomAuraContainerTemplate")
			local function Init(button)
				button:SetIcon(button:CreateTexture())
				button:SetDurationCooldown(CreateFrame("Cooldown", nil, button, "CooldownFrameTemplate"))
			end
			container:AddAuraGroup("buffs", "HELPFUL", { initializeFrame = Init, maxFrameCount = 3 })
			container:AddAuraGroup("debuffs", "HARMFUL", { initializeFrame = Init })
			if unit then container:SetUnit(unit) end
			return container
		end

		-- The icons a group's shown buttons display, in order, and its hidden count.
		local function Shown(key)
			local icons, hidden = {}, 0
			for index = 1, container:GetAuraGroupFrameCount(key) do
				local button = container:GetAuraGroupFrame(key, index)
				if button:IsShown() then
					icons[#icons + 1] = button:GetIcon():GetTexture()
				else
					hidden = hidden + 1
				end
			end
			return icons, hidden
		end

		it("shows one button per matching aura in order on SetUnit, up to the group's maximum", function()
			for icon = 1, 4 do State.AddAura("target", { icon = icon, duration = 10 }) end
			State.AddAura("target", { icon = 99, isHarmful = true })
			Container("target")
			assert.same({ { 1, 2, 3 }, 7 }, { Shown("buffs") })
			assert.same({ { 99 }, 9 }, { Shown("debuffs") })
			local _, aura = container:GetAuraGroupFrame("buffs", 1):GetAuraInstance()
			assert.equals(AuraContainerAuraDataType.Aura, aura.auraType)

			container:SetAuraGroupMaxFrameCount("buffs", 2)
			assert.same({ 1, 2 }, (Shown("buffs")))
			container:SetAuraGroupEnabled("debuffs", false)
			assert.same({}, (Shown("debuffs")))
		end)

		it("follows UNIT_AURA as auras are added, updated and removed", function()
			Container("target")
			assert.same({ {}, 10 }, { Shown("buffs") })
			local renew = State.AddAura("target", { icon = 135953, duration = 15 })
			local shield = State.AddAura("target", { icon = 135940, duration = 30 })
			assert.same({ 135953, 135940 }, (Shown("buffs")))

			local button = container:GetAuraGroupFrame("buffs", 1)
			Mock.Advance(5)
			State.UpdateAura("target", renew, { icon = 135954, duration = 15 })
			assert.same({ 135954, 135940 }, (Shown("buffs")))
			local info = adapter.Cooldown(button:GetDurationCooldown())
			assert.same({ GetTime(), 15 }, { info.start, info.duration })

			State.RemoveAura("target", renew)
			assert.same({ { 135940 }, 9 }, { Shown("buffs") })
			State.RemoveAura("target", shield)
			assert.same({}, (Shown("buffs")))
		end)

		it("ignores other units and rereads its own on UpdateAllAuras", function()
			Container("target")
			State.AddAura("focus", { icon = 7 })
			assert.same({}, (Shown("buffs")))
			container.__state.unit = "focus"
			container:UpdateAllAuras()
			assert.same({ 7 }, (Shown("buffs")))
		end)

		it("flows the shown buttons by layout index and sizes the container to them", function()
			for icon = 1, 3 do State.AddAura("player", { icon = icon }) end
			State.AddAura("player", { icon = 9, isHarmful = true })
			Container()
			container:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)
			container:SetAuraGroupLayout("buffs", { elementWidth = 20, elementHeight = 20, elementSpacing = 2, layoutIndex = 2 })
			container:SetAuraGroupLayout("debuffs", { elementWidth = 30, elementHeight = 30, layoutIndex = 1 })
			container:SetFlowLayoutMaximumLineSize(80)
			container:SetUnit("player")
			local function Point(key, index)
				local _, _, _, x, y = container:GetAuraGroupFrame(key, index):GetPoint(1)
				return { x, y }
			end
			assert.same({ 0, 0 }, Point("debuffs", 1))
			assert.same({ 30, 0 }, Point("buffs", 1))
			assert.same({ 52, 0 }, Point("buffs", 2))
			-- The third buff no longer fits on the line of 80.
			assert.same({ 0, -30 }, Point("buffs", 3))
			assert.same({ 72, 50 }, { container:GetSize() })
		end)

		it("assigns auras to buttons that deny addon access in combat, which addons still may not touch", function()
			Container("target")
			Mock.aurasSecret, Mock.inCombat = true, true
			local button = container:GetAuraGroupFrame("buffs", 1)
			local function Assigned() return Mock.RunUntainted(button.HasAuraInstance, button) end
			local renew
			assert.has_no_error(function() renew = State.AddAura("target", { icon = 135953 }) end)
			assert.is_true(Assigned())
			assert.has_no_error(function() container:UpdateAllAuras() end)
			assert.has_no_error(function() State.RemoveAura("target", renew) end)
			assert.is_false(Assigned())
			assert.has_error(function() button:Hide() end, "expected the button to deny addon code")
		end)

		it("builds another batch of buttons when a group runs out", function()
			for icon = 1, 12 do State.AddAura("player", { icon = icon, isHarmful = true }) end
			Container("player")
			assert.equals(20, container:GetAuraGroupFrameCount("debuffs"))
			assert.equals(12, #Shown("debuffs"))
		end)
	end)
end)
