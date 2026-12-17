local _, ns = ...

-- A panel that shows on PLAYER_ENTERING_WORLD, says "ready" a second later
-- and counts the clicks on its button. /driver on, off, boom (raises) and
-- report (hands an error to geterrorhandler) drive it from the chat box.
local panel = CreateFrame("Frame", "DriverAddonPanel", UIParent)
panel:SetSize(160, 60)
panel:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 10, -20)
panel:Hide()
local background = panel:CreateTexture(nil, "BACKGROUND")
background:SetAllPoints()
background:SetColorTexture(0.1, 0.1, 0.2, 1)
panel.Background = background
local label = panel:CreateFontString(nil, "OVERLAY")
label:SetFont("Fonts\\FRIZQT__.TTF", 12, "")
label:SetPoint("TOP", 0, -8)
label:SetText("waiting")
panel.Label = label
local button = CreateFrame("Button", nil, panel)
button:SetSize(40, 20)
button:SetPoint("BOTTOM", 0, 8)
panel.Button = button

ns.panel, ns.clicks = panel, 0
button:SetScript("OnClick", function()
	ns.clicks = ns.clicks + 1
	label:SetText("clicked " .. ns.clicks)
end)
panel:RegisterEvent("PLAYER_ENTERING_WORLD")
panel:SetScript("OnEvent", function(_, _, isLogin)
	ns.isLogin = isLogin
	panel:Show()
	C_Timer.After(1, function() label:SetText("ready") end)
end)

SLASH_DRIVERADDON1 = "/driver"
SlashCmdList.DRIVERADDON = function(message)
	if message == "on" then
		panel:Show()
		print("Driver Addon:", "on")
	elseif message == "off" then
		panel:Hide()
		print("Driver Addon:", "off")
	elseif message == "boom" then
		error("Driver Addon: boom")
	elseif message == "report" then
		geterrorhandler()("Driver Addon: reported")
	end
end
