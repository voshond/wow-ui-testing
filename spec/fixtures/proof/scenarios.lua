local Helpers = require("spec.mock.helpers")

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

return {
	{ name = "panel", build = Panel },
	{ name = "panel-wide", build = function()
		local panel = Panel()
		panel:SetWidth(300)
		return panel
	end },
	{ name = "pulse", build = Pulse },
}
