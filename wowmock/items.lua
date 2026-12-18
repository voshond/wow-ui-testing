--[[
Bags, items, the cursor, the trade window and the friend list for scenarios.
The setters extend wowmock/state.lua's State (Mock.State) and fire the events
the client fires for each change; C_Container, C_Item, the cursor, the trade
functions and C_FriendList read the same state.

	local State = require("wowmock.state")
	State.SetItems({ [2589] = { name = "Linen Cloth", icon = 132889, quality = 1, maxStack = 200 } })
	State.SetBags({ [0] = { { itemID = 2589, stackCount = 20 } } }) -- BAG_UPDATE(0), BAG_UPDATE_DELAYED
	State.OpenTrade("Alt")                                           -- "npc" is Alt; TRADE_SHOW
	C_Container.PickupContainerItem(0, 1)                            -- the stack is on the cursor, locked
	ClickTradeButton(1)                                              -- TRADE_PLAYER_ITEM_CHANGED(1)
	State.CompleteTrade()                                            -- the stack leaves the bag

Items are keyed by itemID: { name, icon, quality, itemType, itemSubType,
equipLoc, classID, subClassID, maxStack, hasNoValue }. A bag is a list of
slots, each nil (empty) or { itemID, stackCount, isLocked, isBound }, with an
optional `size` for empty slots after the last item. The slot's other
ContainerItemInfo fields come from its item, so a slot may override them.

Picking up a stack locks its slot and puts it on the cursor, as in the
client: the stack only moves when it is put down. A stack in the trade
window stays locked in its bag until the trade completes or closes.
]]
local State = require("wowmock.state")

local Items = {}

-- The client's trade window: six slots and the "will not be traded" slot.
local TRADE_SLOTS = 7
-- INV_Misc_QuestionMark: the icon of an item the client has no data for.
local UNKNOWN_ICON = 134400
-- Enum.Profession -> the SkillLine ID of that profession.
local PROFESSION_SKILL_LINES = { [0] = 129, 164, 165, 171, 182, 185, 186, 197, 202, 333, 356, 393, 755, 773, 794 }
local QUALITY_COLORS = { [0] = "ff9d9d9d", "ffffffff", "ff1eff00", "ff0070dd", "ffa335ee", "ffff8000",
	"ffe6cc80", "ff00ccff", "ff00ccff" }

local Mock -- the mock this state is installed into (Items.Install)
local items -- itemID -> item record (SetItems)
local bags -- bagID -> { size = n, [slot] = slot record }
local held -- the bag slot whose stack is on the cursor: { bag, slot }, or nil
-- The open trade, or nil: { name, slots = { [i] = { bag, slot } }, player, target,
-- targetItems = { [i] = slot record }, playerMoney, targetMoney }
local trade
local tradeRequests -- names InitiateTrade asked, in order
local friends -- FriendInfo records, online first
local nextFriendGuid

local function Fire(event, ...)
	assert(Mock.API.Snapshot().events[event], event .. " is not a client event")
	Mock.FireEvent(event, ...)
end

local function Copy(value)
	if type(value) ~= "table" then return value end
	local copy = {}
	for key, field in pairs(value) do copy[key] = Copy(field) end
	return copy
end

-- Items ------------------------------------------------------------------------

local function Link(itemID)
	local item = items[itemID] or {}
	return string.format("|c%s|Hitem:%d::::::::::::::::|h[%s]|h|r", QUALITY_COLORS[item.quality or 1] or QUALITY_COLORS[1],
		itemID, item.name or "")
end

-- The itemID an ItemInfo argument names: an ID, an item link or string, or a known item's name.
local function ItemID(itemInfo)
	if type(itemInfo) == "number" then return itemInfo end
	if type(itemInfo) ~= "string" then return nil end
	local id = tonumber(itemInfo) or tonumber(itemInfo:match("item:(%d+)"))
	if id then return id end
	for itemID, item in pairs(items) do
		if item.name == itemInfo then return itemID end
	end
end

--[[
Adds items to the catalog C_Item answers from: { [itemID] = { name, icon,
quality, itemType, itemSubType, equipLoc, classID, subClassID, maxStack,
hasNoValue } }. An item already known takes the new record. Fires nothing:
the client knows its item data without events.
]]
function State.SetItems(records)
	for itemID, record in pairs(records) do
		assert(type(itemID) == "number", "SetItems: items are keyed by itemID")
		items[itemID] = Copy(record)
	end
end

-- Bags -------------------------------------------------------------------------

local function Bag(bagID)
	return bags[bagID] or { size = 0 }
end

local function Slot(bagID, slotIndex)
	return Bag(bagID)[slotIndex]
end

local function ContainerItemInfo(slot)
	local item = items[slot.itemID] or {}
	local info = {
		iconFileID = item.icon or UNKNOWN_ICON, stackCount = 1, isLocked = false, quality = item.quality,
		isReadable = false, hasLoot = false, hyperlink = Link(slot.itemID), isFiltered = false,
		hasNoValue = item.hasNoValue == true, isBound = false, itemName = item.name or "",
	}
	for key, value in pairs(slot) do info[key] = value end
	return info
end

local function FireLock(bagID, slotIndex)
	Fire("ITEM_LOCK_CHANGED", bagID, slotIndex)
end

local function FireBags(bagIDs)
	local sorted = {}
	for bagID in pairs(bagIDs) do sorted[#sorted + 1] = bagID end
	table.sort(sorted)
	for _, bagID in ipairs(sorted) do Fire("BAG_UPDATE", bagID) end
	Fire("BAG_UPDATE_DELAYED")
end

-- Puts a bag slot's stack on the cursor, or empties it (nil): CURSOR_CHANGED.
local function SetCursor(bagID, slotIndex)
	local old = held and Enum.UICursorType.Item or Enum.UICursorType.Default
	held = bagID and { bagID, slotIndex } or nil
	local slot = held and Slot(bagID, slotIndex)
	Mock.cursorInfo = slot and { "item", slot.itemID, Link(slot.itemID) } or nil
	local new = held and Enum.UICursorType.Item or Enum.UICursorType.Default
	Fire("CURSOR_CHANGED", new == Enum.UICursorType.Default, new, old, 0)
end

--[[
Sets the given bags: { [bagID] = { slot, ... , size = n? } } with each slot
nil or { itemID, stackCount, isLocked, isBound } and any other
ContainerItemInfo field. A bag's size is `size` or its last slot. Bags not
given keep their slots. Drops a stack on the cursor and fires BAG_UPDATE for
each bag, then BAG_UPDATE_DELAYED.
]]
function State.SetBags(given)
	local changed = {}
	for bagID, slots in pairs(given) do
		assert(type(bagID) == "number", "SetBags: bags are keyed by bagID (Enum.BagIndex)")
		local bag = { size = slots.size or table.maxn(slots) }
		for slotIndex = 1, bag.size do
			local slot = slots[slotIndex]
			if slot then
				assert(type(slot.itemID) == "number", "SetBags: slot " .. slotIndex .. " of bag " .. bagID .. " has no itemID")
				bag[slotIndex] = Copy(slot)
				bag[slotIndex].stackCount = slot.stackCount or 1
				bag[slotIndex].isLocked = slot.isLocked == true
				bag[slotIndex].isBound = slot.isBound == true
			end
		end
		bags[bagID] = bag
		changed[bagID] = true
	end
	if held and changed[held[1]] then
		held, Mock.cursorInfo = nil, nil
	end
	FireBags(changed)
end

local function Unlock(bagID, slotIndex)
	local slot = Slot(bagID, slotIndex)
	if slot and slot.isLocked then
		slot.isLocked = false
		FireLock(bagID, slotIndex)
	end
end

local function InTrade(bagID, slotIndex)
	for i = 1, TRADE_SLOTS do
		local placed = trade and trade.slots[i]
		if placed and placed[1] == bagID and placed[2] == slotIndex then return i end
	end
end

-- Puts the held stack down on a bag slot: back, onto an empty slot, onto the
-- same item up to its stack size, or swapped with another stack.
local function PutDown(bagID, slotIndex)
	local fromBag, fromSlot = held[1], held[2]
	local source, target = Slot(fromBag, fromSlot), Slot(bagID, slotIndex)
	local changed = { [fromBag] = true, [bagID] = true }
	if fromBag == bagID and fromSlot == slotIndex then
		Unlock(fromBag, fromSlot)
		SetCursor(nil)
		return
	end
	if target and (target.isLocked or InTrade(bagID, slotIndex)) then return end
	source.isLocked = false
	local maxStack = (items[source.itemID] or {}).maxStack or 1
	if target and target.itemID == source.itemID and target.stackCount < maxStack then
		local moved = math.min(source.stackCount, maxStack - target.stackCount)
		target.stackCount = target.stackCount + moved
		source.stackCount = source.stackCount - moved
		if source.stackCount == 0 then bags[fromBag][fromSlot] = nil end
	else
		bags[bagID][slotIndex], bags[fromBag][fromSlot] = source, target
	end
	FireLock(fromBag, fromSlot)
	SetCursor(nil)
	FireBags(changed)
end

-- Trade ------------------------------------------------------------------------

local function TradeSlotItem(index)
	local placed = trade and trade.slots[index]
	return placed and Slot(placed[1], placed[2])
end

local function FireAccept()
	Fire("TRADE_ACCEPT_UPDATE", trade.player, trade.target)
end

-- A change to the offer takes back both sides' accept, as in the client.
local function ResetAccept()
	if trade.player ~= 0 or trade.target ~= 0 then
		trade.player, trade.target = 0, 0
		FireAccept()
	end
end

-- Ends the trade: the stacks in it unlock, "npc" empties, TRADE_CLOSED.
local function EndTrade()
	if not trade then return end
	local slots = trade.slots
	trade = nil
	for i = 1, TRADE_SLOTS do
		if slots[i] then Unlock(slots[i][1], slots[i][2]) end
	end
	State.RemoveUnit("npc")
	Fire("TRADE_CLOSED")
end

--[[
Opens the trade window with `name` ("Name" or "Name-Realm"), as when they
accept the player's request: "npc" is that player, and TRADE_SHOW fires.
`fields` are SetUnit fields for them. An open trade closes first.
]]
function State.OpenTrade(name, fields)
	assert(type(name) == "string", "OpenTrade(name)")
	EndTrade()
	local unit = Copy(fields or {})
	unit.name, unit.realm = name:match("^([^-]+)-?(.*)$")
	if unit.realm == "" then unit.realm = nil end
	State.SetNpc(unit)
	trade = { name = name, slots = {}, player = 0, target = 0, targetItems = {}, playerMoney = 0, targetMoney = 0 }
	Fire("TRADE_SHOW")
end

--[[
The trade partner's offer: `items` ({ [slot] = { itemID, stackCount, isUsable,
enchantment } }, slots 1 to 7) replaces their items and `money` (copper, nil
keeps it) their money. Fires TRADE_TARGET_ITEM_CHANGED for each slot it sets
or empties, TRADE_MONEY_CHANGED when the money changed, then takes back both
accepts. A stand-in: the client may skip slots that stay the same.
]]
function State.SetTradeTarget(items, money)
	assert(trade, "SetTradeTarget: no trade is open")
	local changed = false
	for i = 1, TRADE_SLOTS do
		local old, new = trade.targetItems[i], items and items[i]
		if new then
			assert(type(new.itemID) == "number", "SetTradeTarget: slot " .. i .. " has no itemID")
			new = Copy(new)
			new.stackCount = new.stackCount or 1
			if new.isUsable == nil then new.isUsable = true end
		end
		trade.targetItems[i] = new
		if old or new then
			changed = true
			Fire("TRADE_TARGET_ITEM_CHANGED", i)
		end
	end
	if money and money ~= trade.targetMoney then
		trade.targetMoney = money
		changed = true
		Fire("TRADE_MONEY_CHANGED")
	end
	if changed then ResetAccept() end
end

-- The trade partner accepts (true) or takes it back: TRADE_ACCEPT_UPDATE.
-- When the player accepted already, the trade completes (State.CompleteTrade).
function State.AcceptTrade(accepted)
	assert(trade, "AcceptTrade: no trade is open")
	if accepted ~= false and trade.player == 1 then
		State.CompleteTrade()
		return
	end
	trade.target = accepted == false and 0 or 1
	FireAccept()
end

-- The trade partner cancels, or walks away: TRADE_CLOSED.
function State.CloseTrade()
	EndTrade()
end

--[[
Completes the open trade: both sides accept (TRADE_ACCEPT_UPDATE), the
player's stacks leave their bags, the client says so (UI_INFO_MESSAGE with
LE_GAME_ERR_TRADE_COMPLETE and ERR_TRADE_COMPLETE), the window closes
(TRADE_CLOSED), then BAG_UPDATE for each bag that changed and
BAG_UPDATE_DELAYED. The money both offered moves (GetMoney), then
PLAYER_MONEY. Stand-ins:
LE_GAME_ERR_TRADE_COMPLETE's value (wowmock/init.lua), the place of
UI_INFO_MESSAGE and PLAYER_MONEY among the events, and the partner's items,
which do not enter the bags. Returns the stacks traded away.
]]
function State.CompleteTrade()
	assert(trade, "CompleteTrade: no trade is open")
	trade.player, trade.target = 1, 1
	FireAccept()
	local traded, changed = {}, {}
	for i = 1, TRADE_SLOTS - 1 do
		local placed = trade.slots[i]
		if placed then
			traded[#traded + 1] = Copy(Slot(placed[1], placed[2]))
			bags[placed[1]][placed[2]] = nil
			changed[placed[1]] = true
			trade.slots[i] = nil
		end
	end
	local money = trade.targetMoney - trade.playerMoney
	Fire("UI_INFO_MESSAGE", LE_GAME_ERR_TRADE_COMPLETE, ERR_TRADE_COMPLETE)
	EndTrade()
	if next(changed) then FireBags(changed) end
	if money ~= 0 then
		Mock.money = Mock.money + money
		Fire("PLAYER_MONEY")
	end
	return traded
end

-- The open trade for checks in specs: { name, items = { [slot] = ContainerItemInfo },
-- player, target (accept states), targetItems, playerMoney, targetMoney }, or
-- nil; and the names InitiateTrade asked.
function State.GetTrade()
	local open
	if trade then
		open = { name = trade.name, items = {}, player = trade.player, target = trade.target,
			targetItems = {}, playerMoney = trade.playerMoney, targetMoney = trade.targetMoney }
		for i = 1, TRADE_SLOTS do
			local slot = TradeSlotItem(i)
			if slot then open.items[i] = ContainerItemInfo(slot) end
			if trade.targetItems[i] then open.targetItems[i] = ContainerItemInfo(trade.targetItems[i]) end
		end
	end
	return open, Copy(tradeRequests)
end

-- Friends ----------------------------------------------------------------------

--[[
Sets the character friend list: FriendInfo records ({ name, connected,
className, area, notes, guid, level, dnd, afk, rafLinkType }); missing
fields take a connected level 60 friend's values. Online friends come first,
as in the client. Fires FRIENDLIST_UPDATE.
]]
function State.SetFriends(list)
	local online, offline = {}, {}
	for _, fields in ipairs(list) do
		assert(type(fields.name) == "string", "SetFriends: every friend needs a name")
		local friend = { connected = true, level = 60, dnd = false, afk = false, rafLinkType = Enum.RafLinkType.None }
		for key, value in pairs(fields) do friend[key] = value end
		if friend.guid == nil then
			nextFriendGuid = nextFriendGuid + 1
			friend.guid = string.format("Player-1-%08X", 0x1000000 + nextFriendGuid)
		end
		table.insert(friend.connected and online or offline, friend)
	end
	friends = online
	for _, friend in ipairs(offline) do friends[#friends + 1] = friend end
	Fire("FRIENDLIST_UPDATE")
end

-- The state for checks in specs: bags, items, the held bag slot and friends.
function State.GetItems()
	return { bags = Copy(bags), items = Copy(items), held = Copy(held), friends = Copy(friends) }
end

-- Readers ----------------------------------------------------------------------

local function InstallReaders()
	_G.C_Item = {
		GetItemInfoInstant = function(itemInfo)
			local itemID = ItemID(itemInfo)
			local item = itemID and items[itemID]
			if item then
				return itemID, item.itemType or "", item.itemSubType or "", item.equipLoc or "",
					item.icon or UNKNOWN_ICON, item.classID or 0, item.subClassID or 0
			end
		end,
		GetItemIconByID = function(itemInfo)
			local item = items[ItemID(itemInfo)]
			return item and (item.icon or UNKNOWN_ICON)
		end,
		GetItemNameByID = function(itemInfo)
			local item = items[ItemID(itemInfo)]
			return item and item.name
		end,
		-- r, g, b and the hex color string of an item quality.
		GetItemQualityColor = function(quality)
			local hex = QUALITY_COLORS[quality] or QUALITY_COLORS[1]
			local r, g, b = tonumber(hex:sub(3, 4), 16), tonumber(hex:sub(5, 6), 16), tonumber(hex:sub(7, 8), 16)
			return r / 255, g / 255, b / 255, hex
		end,
		-- Blizzard's item buttons ask these for their icon overlay. The mock's
		-- items are none of them.
		IsCorruptedItem = function() return false end,
		IsCosmeticItem = function() return false end,
		IsCurioItem = function() return false end,
		IsRelicItem = function() return false end,
		IsDecorItem = function() return false end,
	}
	_G.C_AzeriteEmpoweredItem = { IsAzeriteEmpoweredItemByID = function() return false end }
	_G.C_Soulbinds = { IsItemConduitByItemInfo = function() return false end }
	_G.C_ItemSocketInfo = { IsArtifactRelicItem = function() return false end }
	-- No item has a crafting quality. A profession's skill line is the
	-- client's SkillLine ID (Blizzard_FrameXMLBase's Constants.lua asks).
	_G.C_TradeSkillUI = {
		GetItemCraftedQualityInfo = function() return nil end,
		GetItemReagentQualityInfo = function() return nil end,
		GetProfessionSkillLineID = function(profession) return PROFESSION_SKILL_LINES[profession] or 0 end,
	}
	_G.C_Container = {
		GetContainerNumSlots = function(bagID) return Bag(bagID).size end,
		GetContainerItemInfo = function(bagID, slotIndex)
			local slot = Slot(bagID, slotIndex)
			return slot and ContainerItemInfo(slot)
		end,
		GetContainerItemID = function(bagID, slotIndex)
			local slot = Slot(bagID, slotIndex)
			return slot and slot.itemID
		end,
		GetContainerItemLink = function(bagID, slotIndex)
			local slot = Slot(bagID, slotIndex)
			return slot and Link(slot.itemID)
		end,
		-- With an empty cursor: picks up the stack (a locked one stays). With
		-- a stack on the cursor: puts it down there.
		PickupContainerItem = function(bagID, slotIndex)
			if slotIndex < 1 or slotIndex > Bag(bagID).size then return end
			if held then return PutDown(bagID, slotIndex) end
			local slot = Slot(bagID, slotIndex)
			if not slot or slot.isLocked then return end
			slot.isLocked = true
			FireLock(bagID, slotIndex)
			SetCursor(bagID, slotIndex)
		end,
	}
	_G.CursorHasItem = function() return held ~= nil end
	_G.ClearCursor = function()
		if held then
			Unlock(held[1], held[2])
			SetCursor(nil)
		end
		Mock.cursorInfo = nil
	end

	-- Asks `unit` to trade: the window opens when a scenario answers with State.OpenTrade.
	_G.InitiateTrade = function(unit)
		local name = UnitName(unit)
		if name then tradeRequests[#tradeRequests + 1] = name end
	end
	_G.CloseTrade = function() EndTrade() end
	-- The player cancels the trade: TRADE_CLOSED.
	_G.CancelTrade = function() EndTrade() end
	-- TradeFrame's Trade button. The player accepts: TRADE_ACCEPT_UPDATE(1, target).
	-- When the partner accepted already, the trade completes (State.CompleteTrade).
	_G.AcceptTrade = function()
		if not trade or trade.player == 1 then return end
		if trade.target == 1 then
			State.CompleteTrade()
			return
		end
		trade.player = 1
		FireAccept()
	end
	-- TradeFrame's Cancel button while the player has accepted: takes it back.
	_G.CancelTradeAccept = function()
		if trade and trade.player == 1 then
			trade.player = 0
			FireAccept()
		end
	end
	-- A stand-in: the client puts the spell on the cursor on the partner's
	-- "will not be traded" item. The mock has no spell targeting, so nothing happens.
	_G.ClickTargetTradeButton = function() end
	_G.GetTradePlayerItemLink = function(index)
		local slot = TradeSlotItem(index)
		return slot and Link(slot.itemID)
	end
	-- An empty slot answers itemID 0: TradeFrame.lua compares it (itemID > 0).
	-- The other values of an empty slot are a stand-in.
	_G.GetTradePlayerItemInfo = function(index)
		local slot = TradeSlotItem(index)
		if not slot then return nil, nil, nil, nil, nil, false, false, 0 end
		local info = ContainerItemInfo(slot)
		return info.itemName, info.iconFileID, info.stackCount, info.quality, nil, false, info.isBound, info.itemID
	end
	_G.GetTradeTargetItemLink = function(index)
		local slot = trade and trade.targetItems[index]
		return slot and Link(slot.itemID)
	end
	_G.GetTradeTargetItemInfo = function(index)
		local slot = trade and trade.targetItems[index]
		if not slot then return nil, nil, nil, nil, nil, nil, 0 end
		local info = ContainerItemInfo(slot)
		return info.itemName, info.iconFileID, info.stackCount, info.quality, slot.isUsable, slot.enchantment,
			slot.itemID
	end
	_G.GetPlayerTradeMoney = function() return trade and trade.playerMoney or 0 end
	_G.GetTargetTradeMoney = function() return trade and trade.targetMoney or 0 end
	-- The mock's cursor never holds money.
	_G.GetCursorMoney = function() return 0 end
	_G.C_TradeInfo = {
		-- The player's money in the trade: PLAYER_TRADE_MONEY when it changed,
		-- and both accepts are taken back.
		SetTradeMoney = function(copper)
			if not trade or copper == trade.playerMoney then return end
			trade.playerMoney = copper
			Fire("PLAYER_TRADE_MONEY")
			ResetAccept()
		end,
		-- A stand-in: the client's warning about a changed offer is never shown.
		ShouldShowTradeOfferWarning = function() return false end,
	}
	-- With a stack on the cursor: puts it in the trade slot, and the slot's
	-- stack goes back to its bag. With an empty cursor: picks the slot's stack up.
	_G.ClickTradeButton = function(index)
		if not trade or index < 1 or index > TRADE_SLOTS then return end
		local placed = trade.slots[index]
		if held then
			trade.slots[index] = held
			SetCursor(nil)
			if placed then Unlock(placed[1], placed[2]) end
		elseif placed then
			trade.slots[index] = nil
			SetCursor(placed[1], placed[2])
		else
			return
		end
		Fire("TRADE_PLAYER_ITEM_CHANGED", index)
		ResetAccept()
	end

	-- ShowFriends asks the server: FRIENDLIST_UPDATE comes with the next frame.
	_G.C_FriendList = {
		GetNumFriends = function() return #friends end,
		GetNumOnlineFriends = function()
			local count = 0
			for _, friend in ipairs(friends) do
				if friend.connected then count = count + 1 end
			end
			return count
		end,
		GetFriendInfoByIndex = function(index) return Copy(friends[index]) end,
		GetFriendInfo = function(name)
			for _, friend in ipairs(friends) do
				if friend.name == name then return Copy(friend) end
			end
		end,
		ShowFriends = function() C_Timer.After(0, function() Fire("FRIENDLIST_UPDATE") end) end,
	}
end

-- Resets bags, items, the cursor, trade and friends for `mock` (Mock.Install):
-- an empty 16 slot backpack, no other bags, no items, no friends.
function Items.Install(mock)
	Mock = mock
	items, held, trade, tradeRequests, friends, nextFriendGuid = {}, nil, nil, {}, {}, 0
	bags = { [0] = { size = 16 } }
	InstallReaders()
end

return Items
