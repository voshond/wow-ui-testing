local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock
local Blizzard = require("wowmock.blizzard")
local MockState = require("wowproof.adapters.mock_state")
local Layout = require("wowproof.layout")
local Paint = require("wowproof.paint")
local Quads = require("wowproof.quads")

local AURA_BUTTON_FILES = {
	"Blizzard_AuraContainerShared.lua", "Blizzard_AuraContainerUtil.lua",
	"Blizzard_AuraButton.lua", "Blizzard_AuraButton.xml",
	"Blizzard_CustomAuraButton.lua", "Blizzard_CustomAuraButton.xml",
}

describe("wowmock Blizzard aura buttons", function()
	local adapter

	before_each(function()
		Mock.Install()
		Mock.InstallUI()
		Blizzard.Load("Blizzard_PrivateAurasUI", { files = { "Shared/PrivateAurasTooltip.lua" } })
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

	it("lets a native aura container's buttons use the template once it is loaded", function()
		local container = CreateFrame("AuraContainer", nil, UIParent, "CustomAuraContainerTemplate")
		local made
		container:AddAuraGroup("buffs", "HELPFUL", { initializeFrame = function(button) made = made or button end })
		assert.equals(CustomAuraButtonPrivateMixin.ApplyIcon, rawget(made, "ApplyIcon"))
		local icon = made:CreateTexture()
		made:SetIcon(icon)
		assert.same({}, made.__calls)
	end)
end)
