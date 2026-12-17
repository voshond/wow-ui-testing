local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock
local State = require("wowmock.state")

describe("wowmock group leader, invites, surnames and client constants", function()
	local seen

	local function Seen()
		local events = seen
		seen = {}
		return events
	end

	local function ShownPopup()
		local shown
		StaticPopup_ForEachShownDialog(function(dialog) shown = dialog end)
		return shown
	end

	before_each(function()
		Mock.Install()
		State.Preset("solo")
		seen = {}
		local frame = CreateFrame("Frame")
		for _, event in ipairs({ "GROUP_ROSTER_UPDATE", "PARTY_LEADER_CHANGED", "PARTY_INVITE_REQUEST",
			"PARTY_INVITE_CANCEL", "UNIT_NAME_UPDATE" }) do
			frame:RegisterEvent(event)
		end
		frame:SetScript("OnEvent", function(_, event, ...)
			seen[#seen + 1] = select("#", ...) > 0 and { event, ... } or event
		end)
	end)

	it("makes the player lead a new group unless another member does", function()
		assert.is_false(UnitIsGroupLeader("player"))
		State.SetGroup({ members = { { name = "Mendwell" }, { name = "Pyra" } } })
		assert.same({ "GROUP_ROSTER_UPDATE", "PARTY_LEADER_CHANGED" }, Seen())
		assert.is_true(UnitIsGroupLeader("player"))
		assert.is_false(UnitIsGroupLeader("party1"))

		State.SetGroup({ leader = "party2", members = { { name = "Mendwell" }, { name = "Pyra" } } })
		assert.same({ "GROUP_ROSTER_UPDATE", "PARTY_LEADER_CHANGED" }, Seen())
		assert.is_false(UnitIsGroupLeader("player"))
		assert.is_true(UnitIsGroupLeader("party2"))

		State.SetGroup(nil)
		assert.same({ "GROUP_ROSTER_UPDATE", "PARTY_LEADER_CHANGED" }, Seen())
		assert.is_false(UnitIsGroupLeader("player"))
		assert.is_false(UnitIsGroupLeader("party2"))
	end)

	it("passes the lead and ranks the raid leader", function()
		State.SetGroup({ raid = true, members = { { name = "Raider2" }, { name = "Raider3" } } })
		Seen()
		assert.equals(2, select(2, GetRaidRosterInfo(1)))
		State.SetGroupLeader("raid3")
		assert.same({ "PARTY_LEADER_CHANGED", "GROUP_ROSTER_UPDATE" }, Seen())
		assert.is_true(UnitIsGroupLeader("raid3"))
		assert.equals(0, select(2, GetRaidRosterInfo(1)))
		assert.equals(2, select(2, GetRaidRosterInfo(3)))
		State.SetGroupLeader("raid3")
		assert.same({}, Seen())
	end)

	it("refuses a leader outside the group", function()
		assert.has_error(function() State.SetGroupLeader("player") end)
		assert.has_error(function() State.SetGroup({ leader = "party3", members = { { name = "Mendwell" } } }) end)
		State.SetGroup({ members = { { name = "Mendwell" } } })
		assert.has_error(function() State.SetGroupLeader("raid2") end)
	end)

	it("records the player's invites and fires nothing", function()
		C_PartyInfo.InviteUnit("Wintersong Holdings")
		C_PartyInfo.InviteUnit("Alt")
		assert.same({}, Seen())
		assert.same({ "Wintersong Holdings", "Alt" }, State.GetInvites().sent)
	end)

	it("shows the client's popup for an invite, then fires PARTY_INVITE_REQUEST", function()
		local popupText
		local frame = CreateFrame("Frame")
		frame:RegisterEvent("PARTY_INVITE_REQUEST")
		frame:SetScript("OnEvent", function()
			local dialog = ShownPopup()
			popupText = dialog and dialog:GetTextFontString():GetText()
		end)
		State.RequestInvite("Wintersong Holdings", { inviterGUID = "Player-1-0000ABCD" })
		assert.same({ { "PARTY_INVITE_REQUEST", "Wintersong Holdings", false, false, false, false, false, false,
			"Player-1-0000ABCD", false } }, Seen())
		assert.equals("Wintersong Holdings invites you to a group.", popupText)
		assert.equals("PARTY_INVITE", ShownPopup().which)
		assert.same({ name = "Wintersong Holdings" }, State.GetInvites().incoming)
	end)

	it("accepts an invite the way an addon does, and the popup's hide declines nothing", function()
		State.RequestInvite("Wintersong Holdings")
		AcceptGroup()
		StaticPopup_Hide("PARTY_INVITE")
		assert.is_nil(ShownPopup())
		assert.equals("accepted", State.GetInvites().incoming.answer)
	end)

	it("answers an invite through the popup's buttons", function()
		State.RequestInvite("Alt")
		Mock.AcceptPopup()
		assert.equals("accepted", State.GetInvites().incoming.answer)
		State.RequestInvite("Alt")
		Mock.CancelPopup()
		assert.equals("declined", State.GetInvites().incoming.answer)
		DeclineGroup()
		AcceptGroup()
		assert.equals("declined", State.GetInvites().incoming.answer)
	end)

	it("hides the popup when the inviter cancels", function()
		State.RequestInvite("Alt", { isNativeRealm = true })
		assert.is_not_nil(ShownPopup():GetTextFontString():GetText():find("another realm", 1, true))
		Seen()
		State.CancelInvite()
		assert.same({ "PARTY_INVITE_CANCEL" }, Seen())
		assert.is_nil(ShownPopup())
		assert.equals("canceled", State.GetInvites().incoming.answer)
	end)

	it("returns a Forever surname second, else the realm", function()
		State.SetGroup({ members = { { name = "Wintersong", surname = "Holdings" }, { name = "Alt", realm = "Realm" } } })
		assert.same({ "Wintersong", "Holdings" }, { UnitName("party1") })
		assert.same({ "Wintersong", "Holdings" }, { UnitNameUnmodified("party1") })
		assert.same({ "Alt", "Realm" }, { UnitName("party2") })
		Seen()
		State.SetUnit("player", { surname = "Holdings" })
		assert.same({ { "UNIT_NAME_UPDATE", "player" } }, Seen())
		assert.same({ "Tester", "Holdings" }, { UnitName("player") })
	end)

	it("defines the client's party, bag and trade constants", function()
		assert.equals(4, MAX_PARTY_MEMBERS)
		assert.equals(4, NUM_BAG_SLOTS)
		assert.equals(1, NUM_REAGENTBAG_SLOTS)
		assert.equals(5, NUM_TOTAL_EQUIPPED_BAG_SLOTS)
		assert.equals(Enum.BagIndex.ReagentBag, NUM_TOTAL_EQUIPPED_BAG_SLOTS)
		assert.equals(NUM_BAG_SLOTS, Constants.InventoryConstants.NumBagSlots)
		assert.equals(0, BACKPACK_CONTAINER)
		assert.equals("Trade complete.", ERR_TRADE_COMPLETE)
		assert.equals("number", type(LE_GAME_ERR_TRADE_COMPLETE))
		assert.equals("ERR_TRADE_COMPLETE", (GetGameMessageInfo(LE_GAME_ERR_TRADE_COMPLETE)))
	end)
end)
