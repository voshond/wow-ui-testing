local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock
local State = require("wowmock.state")

local LINEN, WOOL, HEARTHSTONE = 2589, 2592, 6948

describe("wowmock bags, items, trade and friends", function()
	local seen

	local function Seen()
		local events = seen
		seen = {}
		return events
	end

	before_each(function()
		Mock.Install()
		seen = {}
		local frame = CreateFrame("Frame")
		for _, event in ipairs({ "BAG_UPDATE", "BAG_UPDATE_DELAYED", "ITEM_LOCK_CHANGED", "CURSOR_CHANGED",
			"TRADE_SHOW", "TRADE_CLOSED", "TRADE_ACCEPT_UPDATE", "TRADE_PLAYER_ITEM_CHANGED", "FRIENDLIST_UPDATE",
			"UI_INFO_MESSAGE", "TRADE_TARGET_ITEM_CHANGED", "TRADE_MONEY_CHANGED", "PLAYER_TRADE_MONEY", "PLAYER_MONEY" }) do
			frame:RegisterEvent(event)
		end
		frame:SetScript("OnEvent", function(_, event, ...)
			seen[#seen + 1] = select("#", ...) > 0 and { event, ... } or event
		end)
		State.SetItems({
			[LINEN] = { name = "Linen Cloth", icon = 132889, quality = 1, itemType = "Tradeskill",
				itemSubType = "Cloth", classID = 7, subClassID = 5, maxStack = 200 },
			[WOOL] = { name = "Wool Cloth", icon = 132911, quality = 1, classID = 7, subClassID = 5, maxStack = 200 },
			[HEARTHSTONE] = { name = "Hearthstone", icon = 134414, quality = 1, classID = 15 },
		})
	end)

	it("starts with an empty backpack and no other bags", function()
		assert.equals(16, C_Container.GetContainerNumSlots(0))
		assert.equals(0, C_Container.GetContainerNumSlots(1))
		assert.is_nil(C_Container.GetContainerItemInfo(0, 1))
		assert.is_false(CursorHasItem())
		assert.equals(0, C_FriendList.GetNumFriends())
	end)

	it("answers item info from the catalog", function()
		assert.same({ LINEN, "Tradeskill", "Cloth", "", 132889, 7, 5 }, { C_Item.GetItemInfoInstant(LINEN) })
		assert.equals(LINEN, (C_Item.GetItemInfoInstant("item:2589")))
		assert.equals(LINEN, (C_Item.GetItemInfoInstant("Linen Cloth")))
		assert.equals(134414, C_Item.GetItemIconByID(HEARTHSTONE))
		assert.equals("Wool Cloth", C_Item.GetItemNameByID(WOOL))
		assert.is_nil(C_Item.GetItemInfoInstant(1))
		assert.is_nil(C_Item.GetItemIconByID(1))
	end)

	it("sets bags and returns the client's ContainerItemInfo", function()
		State.SetBags({
			[0] = { { itemID = LINEN, stackCount = 20 }, nil, { itemID = HEARTHSTONE, isBound = true }, size = 16 },
			[1] = { { itemID = WOOL, stackCount = 5 } },
		})
		assert.same({ { "BAG_UPDATE", 0 }, { "BAG_UPDATE", 1 }, "BAG_UPDATE_DELAYED" }, Seen())
		assert.equals(16, C_Container.GetContainerNumSlots(0))
		assert.equals(1, C_Container.GetContainerNumSlots(1))
		assert.same({
			iconFileID = 132889, stackCount = 20, isLocked = false, quality = 1, isReadable = false, hasLoot = false,
			hyperlink = "|cffffffff|Hitem:2589::::::::::::::::|h[Linen Cloth]|h|r", isFiltered = false,
			hasNoValue = false, itemID = LINEN, isBound = false, itemName = "Linen Cloth",
		}, C_Container.GetContainerItemInfo(0, 1))
		assert.is_nil(C_Container.GetContainerItemInfo(0, 2))
		assert.is_true(C_Container.GetContainerItemInfo(0, 3).isBound)
		assert.equals(1, C_Container.GetContainerItemInfo(0, 3).stackCount)
		assert.equals(WOOL, C_Container.GetContainerItemID(1, 1))
		assert.equals(C_Container.GetContainerItemInfo(1, 1).hyperlink, C_Container.GetContainerItemLink(1, 1))
	end)

	it("picks a stack up, locks it, and puts it down like the client", function()
		State.SetBags({ [0] = { { itemID = LINEN, stackCount = 20 }, { itemID = LINEN, stackCount = 190 }, size = 4 } })
		Seen()
		C_Container.PickupContainerItem(0, 1)
		assert.is_true(CursorHasItem())
		assert.same({ "item", LINEN, C_Container.GetContainerItemLink(0, 1) }, { GetCursorInfo() })
		assert.is_true(C_Container.GetContainerItemInfo(0, 1).isLocked)
		assert.same({ { "ITEM_LOCK_CHANGED", 0, 1 }, { "CURSOR_CHANGED", false, 1, 0, 0 } }, Seen())

		-- A locked stack cannot be picked up again; the cursor puts it down instead.
		C_Container.PickupContainerItem(0, 4)
		assert.is_false(CursorHasItem())
		assert.is_nil(C_Container.GetContainerItemInfo(0, 1))
		assert.same({ itemID = LINEN, stackCount = 20, isLocked = false }, {
			itemID = C_Container.GetContainerItemID(0, 4), stackCount = C_Container.GetContainerItemInfo(0, 4).stackCount,
			isLocked = C_Container.GetContainerItemInfo(0, 4).isLocked })
		assert.same({ { "ITEM_LOCK_CHANGED", 0, 1 }, { "CURSOR_CHANGED", true, 0, 1, 0 }, { "BAG_UPDATE", 0 },
			"BAG_UPDATE_DELAYED" }, Seen())

		-- The same item stacks up to its stack size; the rest stays.
		C_Container.PickupContainerItem(0, 4)
		C_Container.PickupContainerItem(0, 2)
		assert.equals(200, C_Container.GetContainerItemInfo(0, 2).stackCount)
		assert.equals(10, C_Container.GetContainerItemInfo(0, 4).stackCount)
		assert.is_false(C_Container.GetContainerItemInfo(0, 4).isLocked)

		-- Another item swaps.
		State.SetBags({ [0] = { { itemID = LINEN, stackCount = 20 }, { itemID = WOOL, stackCount = 3 } } })
		C_Container.PickupContainerItem(0, 1)
		C_Container.PickupContainerItem(0, 2)
		assert.equals(WOOL, C_Container.GetContainerItemID(0, 1))
		assert.equals(LINEN, C_Container.GetContainerItemID(0, 2))
	end)

	it("clears the cursor and unlocks the stack", function()
		State.SetBags({ [0] = { { itemID = LINEN, stackCount = 20 } } })
		C_Container.PickupContainerItem(0, 1)
		Seen()
		ClearCursor()
		assert.is_false(CursorHasItem())
		assert.is_nil(GetCursorInfo())
		assert.is_false(C_Container.GetContainerItemInfo(0, 1).isLocked)
		assert.same({ { "ITEM_LOCK_CHANGED", 0, 1 }, { "CURSOR_CHANGED", true, 0, 1, 0 } }, Seen())
		-- A locked slot from the scenario cannot be picked up.
		State.SetBags({ [0] = { { itemID = LINEN, isLocked = true } } })
		C_Container.PickupContainerItem(0, 1)
		assert.is_false(CursorHasItem())
	end)

	it("opens a trade with the partner behind npc", function()
		InitiateTrade("player")
		local trade, requests = State.GetTrade()
		assert.is_nil(trade)
		assert.same({ "Tester" }, requests)

		State.OpenTrade("Alt-Realm")
		assert.same({ "TRADE_SHOW" }, Seen())
		assert.same({ "Alt", "Realm" }, { UnitName("npc") })
		assert.same({ name = "Alt-Realm", items = {}, player = 0, target = 0, targetItems = {}, playerMoney = 0,
			targetMoney = 0 }, (State.GetTrade()))
		CloseTrade()
		assert.same({ "TRADE_CLOSED" }, Seen())
		assert.is_nil(UnitName("npc"))
		assert.is_nil(State.GetTrade())
	end)

	it("moves a stack from the cursor into a trade slot like the client", function()
		State.SetBags({ [0] = { { itemID = LINEN, stackCount = 20 }, { itemID = WOOL, stackCount = 5 } } })
		State.OpenTrade("Alt")
		C_Container.PickupContainerItem(0, 1)
		Seen()
		ClickTradeButton(1)
		assert.is_false(CursorHasItem())
		assert.equals(C_Container.GetContainerItemLink(0, 1), GetTradePlayerItemLink(1))
		assert.same({ "Linen Cloth", 132889, 20, 1, nil, false, false, LINEN }, { GetTradePlayerItemInfo(1) })
		assert.is_nil(GetTradePlayerItemLink(2))
		-- The stack stays locked in its bag while it is in the trade.
		assert.is_true(C_Container.GetContainerItemInfo(0, 1).isLocked)
		assert.same({ { "CURSOR_CHANGED", true, 0, 1, 0 }, { "TRADE_PLAYER_ITEM_CHANGED", 1 } }, Seen())

		-- The partner accepts; a change to the offer takes it back.
		State.AcceptTrade()
		assert.same({ { "TRADE_ACCEPT_UPDATE", 0, 1 } }, Seen())
		C_Container.PickupContainerItem(0, 2)
		ClickTradeButton(1)
		assert.equals(C_Container.GetContainerItemLink(0, 2), GetTradePlayerItemLink(1))
		assert.is_false(C_Container.GetContainerItemInfo(0, 1).isLocked)
		local events = Seen()
		assert.same({ "TRADE_PLAYER_ITEM_CHANGED", 1 }, events[#events - 1])
		assert.same({ "TRADE_ACCEPT_UPDATE", 0, 0 }, events[#events])

		-- An empty cursor picks the slot's stack back up.
		ClickTradeButton(1)
		assert.is_true(CursorHasItem())
		assert.is_nil(GetTradePlayerItemLink(1))
		ClearCursor()
		assert.is_false(C_Container.GetContainerItemInfo(0, 2).isLocked)
	end)

	it("completes a trade: the stacks leave the bags", function()
		State.SetBags({ [0] = { { itemID = LINEN, stackCount = 20 } }, [1] = { { itemID = WOOL, stackCount = 5 } } })
		State.OpenTrade("Alt")
		C_Container.PickupContainerItem(0, 1)
		ClickTradeButton(1)
		C_Container.PickupContainerItem(1, 1)
		ClickTradeButton(2)
		Seen()
		local traded = State.CompleteTrade()
		assert.same({ { "TRADE_ACCEPT_UPDATE", 1, 1 }, { "UI_INFO_MESSAGE", LE_GAME_ERR_TRADE_COMPLETE, "Trade complete." },
			"TRADE_CLOSED", { "BAG_UPDATE", 0 }, { "BAG_UPDATE", 1 }, "BAG_UPDATE_DELAYED" }, Seen())
		assert.equals("ERR_TRADE_COMPLETE", (GetGameMessageInfo(LE_GAME_ERR_TRADE_COMPLETE)))
		assert.same({ LINEN, WOOL }, { traded[1].itemID, traded[2].itemID })
		assert.is_nil(C_Container.GetContainerItemInfo(0, 1))
		assert.is_nil(C_Container.GetContainerItemInfo(1, 1))
		assert.is_nil(State.GetTrade())
	end)

	it("unlocks the stacks of a trade the partner cancels", function()
		State.SetBags({ [0] = { { itemID = LINEN, stackCount = 20 } } })
		State.OpenTrade("Alt")
		C_Container.PickupContainerItem(0, 1)
		ClickTradeButton(1)
		Seen()
		State.CloseTrade()
		assert.same({ { "ITEM_LOCK_CHANGED", 0, 1 }, "TRADE_CLOSED" }, Seen())
		assert.is_false(C_Container.GetContainerItemInfo(0, 1).isLocked)
	end)

	it("answers an empty trade slot with itemID 0, as TradeFrame.lua expects", function()
		State.OpenTrade("Alt")
		assert.same({ nil, nil, nil, nil, nil, false, false, 0 }, { GetTradePlayerItemInfo(1) })
		assert.same({ nil, nil, nil, nil, nil, nil, 0 }, { GetTradeTargetItemInfo(1) })
		assert.equals(8, select("#", GetTradePlayerItemInfo(1)))
	end)

	it("shows the partner's offer and takes back both accepts when it changes", function()
		State.OpenTrade("Alt")
		State.AcceptTrade()
		Seen()
		State.SetTradeTarget({ [1] = { itemID = WOOL, stackCount = 3 }, [7] = { itemID = LINEN, isUsable = false } }, 5000)
		assert.same({ { "TRADE_TARGET_ITEM_CHANGED", 1 }, { "TRADE_TARGET_ITEM_CHANGED", 7 }, "TRADE_MONEY_CHANGED",
			{ "TRADE_ACCEPT_UPDATE", 0, 0 } }, Seen())
		assert.same({ "Wool Cloth", 132911, 3, 1, true, nil, WOOL }, { GetTradeTargetItemInfo(1) })
		assert.is_false(select(5, GetTradeTargetItemInfo(7)))
		assert.is_not_nil(GetTradeTargetItemLink(1):find("|Hitem:" .. WOOL .. ":", 1, true))
		assert.is_nil(GetTradeTargetItemLink(2))
		assert.equals(5000, GetTargetTradeMoney())
		assert.same({ 3, 1 }, { State.GetTrade().targetItems[1].stackCount, State.GetTrade().targetItems[7].stackCount })
	end)

	it("accepts, takes the accept back and cancels with the client's trade functions", function()
		State.OpenTrade("Alt")
		Seen()
		AcceptTrade()
		assert.same({ { "TRADE_ACCEPT_UPDATE", 1, 0 } }, Seen())
		AcceptTrade()
		assert.same({}, Seen())
		CancelTradeAccept()
		assert.same({ { "TRADE_ACCEPT_UPDATE", 0, 0 } }, Seen())
		CancelTradeAccept()
		assert.same({}, Seen())
		-- A stand-in: the partner's enchant slot takes no spell on the mock.
		ClickTargetTradeButton(7)
		assert.same({}, Seen())
		CancelTrade()
		assert.same({ "TRADE_CLOSED" }, Seen())
		assert.is_nil(State.GetTrade())
		-- Without a trade they do nothing.
		AcceptTrade()
		CancelTradeAccept()
		assert.same({}, Seen())
	end)

	it("completes the trade when the second side accepts, and moves the money", function()
		Mock.money = 10000
		State.SetBags({ [0] = { { itemID = LINEN, stackCount = 20 } } })
		State.OpenTrade("Alt")
		C_Container.PickupContainerItem(0, 1)
		ClickTradeButton(1)
		C_TradeInfo.SetTradeMoney(2500)
		assert.equals(2500, GetPlayerTradeMoney())
		State.SetTradeTarget(nil, 100)
		AcceptTrade()
		Seen()
		State.AcceptTrade()
		assert.same({ { "TRADE_ACCEPT_UPDATE", 1, 1 }, { "UI_INFO_MESSAGE", LE_GAME_ERR_TRADE_COMPLETE, "Trade complete." },
			"TRADE_CLOSED", { "BAG_UPDATE", 0 }, "BAG_UPDATE_DELAYED", "PLAYER_MONEY" }, Seen())
		assert.equals(7600, GetMoney())
		assert.is_nil(C_Container.GetContainerItemInfo(0, 1))

		-- The partner first, then the player's Trade button.
		State.OpenTrade("Alt")
		State.AcceptTrade()
		Seen()
		AcceptTrade()
		assert.same({ { "TRADE_ACCEPT_UPDATE", 1, 1 }, { "UI_INFO_MESSAGE", LE_GAME_ERR_TRADE_COMPLETE, "Trade complete." },
			"TRADE_CLOSED" }, Seen())
	end)

	it("fires PLAYER_TRADE_MONEY only when the player's money in the trade changes", function()
		C_TradeInfo.SetTradeMoney(100)
		assert.equals(0, GetPlayerTradeMoney())
		State.OpenTrade("Alt")
		State.AcceptTrade()
		Seen()
		C_TradeInfo.SetTradeMoney(100)
		assert.same({ "PLAYER_TRADE_MONEY", { "TRADE_ACCEPT_UPDATE", 0, 0 } }, Seen())
		C_TradeInfo.SetTradeMoney(100)
		assert.same({}, Seen())
		assert.is_false(C_TradeInfo.ShouldShowTradeOfferWarning())
		assert.equals(0, GetCursorMoney())
	end)

	it("sets the friend list, online friends first", function()
		State.SetFriends({
			{ name = "Away", connected = false, level = 0 },
			{ name = "Here", className = "Mage", area = "Stormwind City", notes = "main" },
		})
		assert.same({ "FRIENDLIST_UPDATE" }, Seen())
		assert.equals(2, C_FriendList.GetNumFriends())
		assert.equals(1, C_FriendList.GetNumOnlineFriends())
		local here = C_FriendList.GetFriendInfoByIndex(1)
		assert.same({ "Here", true, "Mage", 60, false, false, Enum.RafLinkType.None },
			{ here.name, here.connected, here.className, here.level, here.dnd, here.afk, here.rafLinkType })
		assert.equals("string", type(here.guid))
		assert.equals("Away", C_FriendList.GetFriendInfoByIndex(2).name)
		assert.is_false(C_FriendList.GetFriendInfo("Away").connected)
		assert.is_nil(C_FriendList.GetFriendInfo("Nobody"))

		C_FriendList.ShowFriends()
		assert.same({}, Seen())
		Mock.RunTimers()
		assert.same({ "FRIENDLIST_UPDATE" }, Seen())
	end)
end)
