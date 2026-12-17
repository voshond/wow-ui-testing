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
local QUALITY_COLORS = { [0] = "ff9d9d9d", "ffffffff", "ff1eff00", "ff0070dd", "ffa335ee", "ffff8000",
	"ffe6cc80", "ff00ccff", "ff00ccff" }

local Mock -- the mock this state is installed into (Items.Install)
local items -- itemID -> item record (SetItems)
local bags -- bagID -> { size = n, [slot] = slot record }
local held -- the bag slot whose stack is on the cursor: { bag, slot }, or nil
local trade -- the open trade: { name, slots = { [i] = { bag, slot } }, player, target }, or nil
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
	trade = { name = name, slots = {}, player = 0, target = 0 }
	Fire("TRADE_SHOW")
end

-- The trade partner accepts (true) or takes it back: TRADE_ACCEPT_UPDATE.
function State.AcceptTrade(accepted)
	assert(trade, "AcceptTrade: no trade is open")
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
(TRADE_CLOSED), then BAG_UPDATE for each bag and BAG_UPDATE_DELAYED.
Stand-ins: LE_GAME_ERR_TRADE_COMPLETE's value (wowmock/init.lua) and the
place of UI_INFO_MESSAGE among the events. Returns the stacks traded away.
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
	Fire("UI_INFO_MESSAGE", LE_GAME_ERR_TRADE_COMPLETE, ERR_TRADE_COMPLETE)
	EndTrade()
	FireBags(changed)
	return traded
end

-- The open trade for checks in specs: { name, items = { [slot] = ContainerItemInfo },
-- player, target } (accept states), or nil; and the names InitiateTrade asked.
function State.GetTrade()
	local open
	if trade then
		open = { name = trade.name, items = {}, player = trade.player, target = trade.target }
		for i = 1, TRADE_SLOTS do
			local slot = TradeSlotItem(i)
			if slot then open.items[i] = ContainerItemInfo(slot) end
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
	_G.GetTradePlayerItemLink = function(index)
		local slot = TradeSlotItem(index)
		return slot and Link(slot.itemID)
	end
	_G.GetTradePlayerItemInfo = function(index)
		local slot = TradeSlotItem(index)
		if slot then
			local info = ContainerItemInfo(slot)
			return info.itemName, info.iconFileID, info.stackCount, info.quality, nil, false, info.isBound, info.itemID
		end
	end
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
