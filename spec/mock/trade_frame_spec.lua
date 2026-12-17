local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock
local State = require("wowmock.state")
local Blizzard = require("wowmock.blizzard")

local LINEN, WOOL = 2589, 2592

-- The frames TradeFrame.xml names outside its templates, with the children
-- its templates give each trade slot ($parent names).
local function XmlFrameNames()
	local handle = assert(io.open(Blizzard.DEFAULT_DIR .. "/Blizzard_UIPanels_Game/Mainline/TradeFrame.xml"))
	local text = handle:read("*a")
	handle:close()
	local names = {}
	for name in text:gmatch('name="([%w_]+)"') do
		if not name:find("Template$") then names[#names + 1] = name end
	end
	for i = 1, 7 do
		for _, side in ipairs({ "TradePlayerItem", "TradeRecipientItem" }) do
			for _, child in ipairs({ "ItemButton", "Name", "NameFrame", "SlotTexture" }) do
				names[#names + 1] = side .. i .. child
			end
		end
	end
	return names
end

describe("Blizzard's TradeFrame on the mock", function()
	before_each(function()
		Mock.Install()
		Mock.InstallUI()
		State.SetItems({
			[LINEN] = { name = "Linen Cloth", icon = 132889, quality = 1, maxStack = 200 },
			[WOOL] = { name = "Wool Cloth", icon = 132911, quality = 2, maxStack = 200 },
		})
		State.SetBags({ [0] = { { itemID = LINEN, stackCount = 20 } } })
	end)

	it("loads with every frame its XML defines, once per install", function()
		local frame = Blizzard.LoadTradeFrame()
		assert.equals(TradeFrame, frame)
		local missing = {}
		for _, name in ipairs(XmlFrameNames()) do
			if _G[name] == nil then missing[#missing + 1] = name end
		end
		assert.same({}, missing)
		assert.is_false(TradeFrame:IsShown())
		assert.equals(frame, Blizzard.LoadTradeFrame())
	end)

	it("opens without InstallUI: the portrait needs only the base client", function()
		Mock.Install()
		State.SetItems({ [LINEN] = { name = "Linen Cloth", icon = 132889, quality = 1, maxStack = 200 } })
		Blizzard.LoadTradeFrame()
		State.OpenTrade("Alt")
		assert.is_true(TradeFrame:IsShown())
	end)

	it("shows on TRADE_SHOW like the client's TradeFrame_OnEvent and fills both sides", function()
		Blizzard.LoadTradeFrame()
		State.OpenTrade("Alt")
		assert.is_true(TradeFrame:IsShown())

		C_Container.PickupContainerItem(0, 1)
		ClickTradeButton(1)
		assert.equals("Linen Cloth", TradePlayerItem1Name:GetText())
		assert.equals(1, TradePlayerItem1ItemButton.hasItem)
		assert.is_nil(TradePlayerItem2ItemButton.hasItem)

		State.SetTradeTarget({ [1] = { itemID = WOOL, stackCount = 4 } }, 12345)
		assert.equals("Wool Cloth", TradeRecipientItem1Name:GetText())
		assert.equals(12345, GetTargetTradeMoney())

		-- The partner accepts: their side lights up.
		State.AcceptTrade()
		assert.is_true(TradeHighlightRecipient:IsShown())
		assert.is_false(TradeHighlightPlayer:IsShown())
	end)

	it("accepts with the Trade button and takes it back with Cancel", function()
		Blizzard.LoadTradeFrame()
		State.OpenTrade("Alt")
		TradeFrameTradeButton:Click()
		assert.equals(1, State.GetTrade().player)
		assert.is_true(TradeHighlightPlayer:IsShown())
		assert.is_false(TradeFrameTradeButton:IsEnabled())

		TradeFrameCancelButton:Click()
		assert.equals(0, State.GetTrade().player)
		assert.is_true(TradeFrame:IsShown())

		-- Cancel without an accept closes the window and the trade.
		TradeFrameCancelButton:Click()
		assert.is_false(TradeFrame:IsShown())
		assert.is_nil(State.GetTrade())
	end)

	it("hides on TRADE_CLOSED when the trade completes", function()
		Blizzard.LoadTradeFrame()
		State.OpenTrade("Alt")
		State.AcceptTrade()
		TradeFrameTradeButton:Click()
		assert.is_false(TradeFrame:IsShown())
		assert.is_nil(State.GetTrade())
	end)

	it("needs TooltipDataHandler.lua before GameTooltip.lua, and says so", function()
		-- Globals outlive Mock.Install: an earlier test may have loaded it.
		_G.TooltipDataHandlerMixin = nil
		local report = Blizzard.Load("Blizzard_GameTooltip", { survey = true, files = { "Mainline/GameTooltip.lua" } })
		assert.equals(1, #report)
		assert.is_not_nil(report[1].error:find("Mixin: mixin 1 is nil: load the file that defines it first", 1, true),
			report[1].error)
	end)
end)
