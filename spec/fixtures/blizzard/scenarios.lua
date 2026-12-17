local Mock = require("wowmock")
local Blizzard = require("wowmock.blizzard")

-- BackdropTemplate from Blizzard_SharedXML/Backdrop.xml and the files its
-- mixin needs, loaded as the client has them.
local function LoadBackdrop()
	Mock.Install()
	Mock.InstallUI()
	Blizzard.Install()
	Blizzard.Load("Blizzard_SharedXMLBase", { files = { "Compat.lua", "TableUtil.lua" } })
	Blizzard.Load("Blizzard_SharedXML", { files = { "Mainline/NineSliceLayouts.lua", "NineSlice.lua", "Backdrop.xml" } })
end

local function Backdrop(parent, info, x, color)
	local frame = CreateFrame("Frame", nil, parent, "BackdropTemplate")
	frame:SetSize(220, 120)
	frame:SetPoint("TOPLEFT", x, 0)
	frame:SetBackdrop(info)
	if color then frame:SetBackdropColor(unpack(color)) end
	return frame
end

return {
	{ name = "backdrop-template", build = function()
		LoadBackdrop()
		local panel = CreateFrame("Frame", "BlizzardBackdropPanel", UIParent)
		panel:SetSize(700, 120)
		panel:SetPoint("TOPLEFT", 20, -20)
		panel.Dialog = Backdrop(panel, BACKDROP_DIALOG_32_32, 0)
		panel.Tutorial = Backdrop(panel, BACKDROP_TUTORIAL_16_16, 240, { 0, 0, 0, 0.8 })
		panel.Gold = Backdrop(panel, BACKDROP_GOLD_DIALOG_32_32, 480)
		return panel
	end },
}
