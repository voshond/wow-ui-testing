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

-- Blizzard's TradeFrame with a trade the scenario opens: a stack on each side,
-- the partner's money, and the partner's accept.
local function TradeFrameScenario()
	local State = require("wowmock.state")
	Mock.Install()
	Mock.InstallUI()
	Mock.money = 250000
	State.SetItems({
		[2589] = { name = "Linen Cloth", icon = 132889, quality = 1, maxStack = 200 },
		[2592] = { name = "Wool Cloth", icon = 132911, quality = 2, maxStack = 200 },
	})
	State.SetBags({ [0] = { { itemID = 2589, stackCount = 20 } } })
	Blizzard.LoadTradeFrame()
	State.OpenTrade("Alt")
	C_Container.PickupContainerItem(0, 1)
	ClickTradeButton(1)
	State.SetTradeTarget({ [1] = { itemID = 2592, stackCount = 4 } }, 12345)
	State.AcceptTrade()
	return TradeFrame
end

return {
	{ name = "trade-frame", build = TradeFrameScenario },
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
