local Helpers = require("spec.mock.helpers")
local Blizzard = require("wowmock.blizzard")

local Mock = Helpers.Mock

-- A panel with a bar that fills on a timer, a label an OnUpdate script
-- counts up, a stretched texture whose stored size the anchors override, and
-- a call the mock records without implementing it.
local function Panel()
	Helpers.LoadSample()
	local panel = CreateFrame("Frame", "FixturePanel", UIParent)
	panel:SetSize(200, 60)
	panel:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 10, -20)
	panel:SetClampedToScreen(true)
	panel:SetClampedToScreen(true)
	panel:SetToplevel(true)
	local background = panel:CreateTexture(nil, "BACKGROUND")
	background:SetSize(50, 50)
	background:SetPoint("TOPLEFT")
	background:SetPoint("BOTTOMRIGHT")
	background:SetColorTexture(0.1, 0.1, 0.2, 1)
	panel.Background = background
	local bar = CreateFrame("StatusBar", nil, panel)
	bar:SetSize(180, 16)
	bar:SetPoint("TOP", 0, -8)
	bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
	bar:SetMinMaxValues(0, 100)
	bar:SetStatusBarColor(0, 1, 0, 1)
	bar:SetValue(10)
	bar:GetStatusBarTexture()
	panel.Bar = bar
	C_Timer.After(2, function() bar:SetValue(90) end)
	local label = panel:CreateFontString(nil, "OVERLAY")
	label:SetPoint("BOTTOM", 0, 8)
	label:SetFont("Fonts\\FRIZQT__.TTF", 12, "")
	label:SetText("0")
	panel.Label = label
	local elapsed = 0
	panel:SetScript("OnUpdate", function(_, step)
		elapsed = elapsed + step
		label:SetText(string.format("%.1f", elapsed))
	end)
	return panel
end

-- A badge that pulses: it grows to 1.5 times its size around its centre and
-- fades in over a second, then bounces back.
local function Pulse()
	Helpers.LoadSample()
	local badge = CreateFrame("Frame", "FixtureBadge", UIParent)
	badge:SetSize(40, 40)
	badge:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 30, -30)
	local fill = badge:CreateTexture(nil, "ARTWORK")
	fill:SetAllPoints()
	fill:SetColorTexture(1, 0.5, 0, 1)
	local pulse = badge:CreateAnimationGroup()
	pulse:SetLooping("BOUNCE")
	local grow = pulse:CreateAnimation("Scale")
	grow:SetScaleFrom(1, 1)
	grow:SetScaleTo(1.5, 1.5)
	grow:SetDuration(1)
	local fade = pulse:CreateAnimation("Alpha")
	fade:SetFromAlpha(0.2)
	fade:SetToAlpha(1)
	fade:SetDuration(1)
	pulse:Play()
	return badge
end

-- Blizzard's aura button template and a native aura container showing the
-- player's buffs: icons with cooldown swipes that fill as --at moves on.
local function Auras()
	Helpers.LoadSample()
	Blizzard.Load("Blizzard_PrivateAurasUI", { files = { "Shared/PrivateAurasTooltip.lua" } })
	Blizzard.Load("Blizzard_AuraContainer", { files = {
		"Blizzard_AuraContainerShared.lua", "Blizzard_AuraContainerUtil.lua",
		"Blizzard_AuraButton.lua", "Blizzard_AuraButton.xml",
		"Blizzard_CustomAuraButton.lua", "Blizzard_CustomAuraButton.xml",
	} })
	for _, duration in ipairs({ 4, 8, 16 }) do Mock.State.AddAura("player", { duration = duration }) end
	local container = CreateFrame("AuraContainer", "FixtureAuras", UIParent, "CustomAuraContainerTemplate")
	container:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 20, -20)
	container:AddAuraGroup("buffs", "HELPFUL", {
		layout = { elementSpacing = 4 },
		initializeFrame = function(button)
			button:SetSize(32, 32)
			local icon = button:CreateTexture(nil, "ARTWORK")
			icon:SetAllPoints()
			button:SetIcon(icon)
			local cooldown = CreateFrame("Cooldown", nil, button, "CooldownFrameTemplate")
			cooldown:SetAllPoints()
			cooldown:SetHideCountdownNumbers(true)
			button:SetDurationCooldown(cooldown)
		end,
	})
	container:SetUnit("player")
	return container
end

return {
	{ name = "panel", build = Panel },
	{ name = "panel-wide", build = function()
		local panel = Panel()
		panel:SetWidth(300)
		return panel
	end },
	{ name = "pulse", build = Pulse },
	{ name = "auras", build = Auras },
}
