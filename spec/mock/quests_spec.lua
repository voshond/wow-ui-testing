local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock
local State = require("wowmock.state")

local ELWYNN, WESTFALL = 1429, 1436

local function Candles()
	return { questID = 60, title = "Kobold Candles", level = 7, header = "Elwynn Forest", uiMapID = ELWYNN,
		x = 0.35, y = 0.55, pushable = true,
		objectives = { { text = "Large Candle: 3/8", type = "item", numFulfilled = 3, numRequired = 8 } },
		description = "Bring me candles.", objectivesText = "Collect 8 Large Candles.",
		completionText = "Return to William Pestle.", money = 75, xp = 450,
		rewards = { { name = "Linen Cloth", texture = 132889, count = 2, itemID = 2589 } },
		choices = { { name = "Boots", texture = 132539, quality = 2, itemID = 2 }, { name = "Gloves", itemID = 3 } } }
end

local function Mine()
	return { questID = 62, title = "The Fargodeep Mine", level = 4, header = "Elwynn Forest", uiMapID = ELWYNN,
		x = 0.40, y = 0.80, isComplete = true,
		objectives = { { text = "Scout through the Fargodeep Mine", type = "event", finished = true, numFulfilled = 1,
			numRequired = 1 } } }
end

local function Westfall()
	return { questID = 64, title = "The Forgotten Heirloom", level = 14, header = "Westfall", uiMapID = WESTFALL,
		x = 0.5, y = 0.5, tag = { tagID = 1, tagName = "Group" }, suggestedGroup = 3,
		classification = Enum.QuestClassification.Campaign, watched = false, canAbandon = false }
end

describe("wowmock quest log", function()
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
		for _, event in ipairs({ "QUEST_ACCEPTED", "QUEST_REMOVED", "QUEST_LOG_UPDATE", "QUEST_TURNED_IN",
			"QUEST_WATCH_LIST_CHANGED", "UNIT_QUEST_LOG_CHANGED", "SUPER_TRACKING_CHANGED" }) do
			frame:RegisterEvent(event)
		end
		frame:SetScript("OnEvent", function(_, event, ...)
			local args = { event, ... }
			seen[#seen + 1] = #args > 1 and args or event
		end)
	end)

	it("starts empty", function()
		assert.same({ 0, 0 }, { C_QuestLog.GetNumQuestLogEntries() })
		assert.is_nil(C_QuestLog.GetInfo(1))
		assert.equals(0, C_QuestLog.GetNumQuestWatches())
		assert.equals(0, C_SuperTrack.GetSuperTrackedQuestID())
		assert.same({}, C_QuestLog.GetAllCompletedQuestIDs())
		assert.equals(0, C_QuestLog.GetSelectedQuest())
	end)

	it("sets the log and fires accepted and removed quests", function()
		State.SetQuests({ Candles(), Westfall() })
		assert.same({ { "QUEST_ACCEPTED", 60 }, { "QUEST_ACCEPTED", 64 }, "QUEST_LOG_UPDATE" }, Seen())
		State.SetQuests({ Candles(), Mine() })
		assert.same({ { "QUEST_REMOVED", 64, false }, { "QUEST_ACCEPTED", 62 }, "QUEST_LOG_UPDATE" }, Seen())
	end)

	it("lists headers in the order of their first quest, each before its quests", function()
		State.SetQuests({ Candles(), Westfall(), Mine(), { questID = 1, title = "Loose" } })
		assert.same({ 6, 4 }, { C_QuestLog.GetNumQuestLogEntries() })
		local rows = {}
		for index = 1, 6 do
			local info = C_QuestLog.GetInfo(index)
			assert.equals(index, info.questLogIndex)
			rows[index] = { info.title, info.questID, info.isHeader }
		end
		assert.same({ { "Loose", 1, false }, { "Elwynn Forest", 0, true }, { "Kobold Candles", 60, false },
			{ "The Fargodeep Mine", 62, false }, { "Westfall", 0, true }, { "The Forgotten Heirloom", 64, false } }, rows)
		assert.equals(3, C_QuestLog.GetLogIndexForQuestID(60))
		assert.equals(3, GetQuestLogIndexByID(60))
		assert.equals(60, C_QuestLog.GetQuestIDForLogIndex(3))
		assert.is_nil(C_QuestLog.GetLogIndexForQuestID(99))
	end)

	it("answers QuestInfo fields from the quest", function()
		State.SetQuests({ Candles(), Westfall() })
		local info = C_QuestLog.GetInfo(2)
		assert.same({ "Kobold Candles", 60, 7, 7, 0, false, true, false, false },
			{ info.title, info.questID, info.level, info.difficultyLevel, info.suggestedGroup, info.isHeader, info.isOnMap,
				info.isHidden, info.isCollapsed })
		assert.equals(Enum.QuestClassification.Normal, info.questClassification)
		assert.equals(Enum.QuestClassification.Campaign, C_QuestLog.GetInfo(4).questClassification)
		assert.equals(3, C_QuestLog.GetInfo(4).suggestedGroup)
		assert.is_false(C_QuestLog.GetInfo(1).isOnMap)
		assert.is_true(C_QuestLog.GetInfo(2) ~= C_QuestLog.GetInfo(2))
	end)

	it("answers the quest readers", function()
		State.SetQuests({ Candles(), Mine(), Westfall() })
		assert.equals("Kobold Candles", C_QuestLog.GetTitleForQuestID(60))
		assert.is_nil(C_QuestLog.GetTitleForQuestID(99))
		assert.is_true(C_QuestLog.IsOnQuest(60))
		assert.is_false(C_QuestLog.IsComplete(60))
		assert.is_true(C_QuestLog.IsComplete(62))
		assert.is_false(C_QuestLog.IsFailed(60))
		assert.equals(14, C_QuestLog.GetQuestDifficultyLevel(64))
		assert.same({ tagID = 1, tagName = "Group" }, C_QuestLog.GetQuestTagInfo(64))
		assert.is_nil(C_QuestLog.GetQuestTagInfo(60))
		assert.equals(3, C_QuestLog.GetSuggestedGroupSize(64))
		assert.equals(0, C_QuestLog.GetSuggestedGroupSize(60))
		assert.is_true(C_QuestLog.IsPushableQuest(60))
		assert.is_false(C_QuestLog.IsPushableQuest(62))
		assert.is_true(C_QuestLog.CanAbandonQuest(60))
		assert.is_false(C_QuestLog.CanAbandonQuest(64))
		assert.is_false(C_QuestLog.CanAbandonQuest(99))
		assert.equals(Enum.QuestClassification.Campaign, C_QuestInfoSystem.GetQuestClassification(64))
		assert.equals(Enum.QuestClassification.Normal, C_QuestInfoSystem.GetQuestClassification(99))
		assert.equals(ELWYNN, GetQuestUiMapID(60))
		assert.equals(0, GetQuestUiMapID(99))
		assert.equals("|cffffff00|Hquest:60:7|h[Kobold Candles]|h|r", GetQuestLink(60))
		assert.is_nil(GetQuestLink(99))
	end)

	it("returns new objective tables each call", function()
		State.SetQuests({ Candles() })
		local objectives = C_QuestLog.GetQuestObjectives(60)
		assert.same({ { text = "Large Candle: 3/8", type = "item", finished = false, numFulfilled = 3, numRequired = 8 } },
			objectives)
		objectives[1].numFulfilled = 8
		assert.equals(3, C_QuestLog.GetQuestObjectives(60)[1].numFulfilled)
		assert.same({}, C_QuestLog.GetQuestObjectives(99))
	end)

	it("greys quests the player outlevels by more than the trivial range", function()
		State.SetUnit("player", { level = 20 })
		State.SetQuests({ Candles(), Westfall(), { questID = 2, title = "Forced", level = 1, isTrivial = false } })
		assert.is_true(C_QuestLog.IsQuestTrivial(60))
		assert.is_false(C_QuestLog.IsQuestTrivial(64))
		assert.is_false(C_QuestLog.IsQuestTrivial(2))
		assert.is_false(C_QuestLog.IsQuestTrivial(99))
	end)

	it("puts quests on their own map", function()
		State.SetQuests({ Candles(), Mine(), Westfall(), { questID = 3, title = "Hidden", uiMapID = ELWYNN, isHidden = true } })
		local quests = C_QuestLog.GetQuestsOnMap(ELWYNN)
		assert.equals(2, #quests)
		assert.same({ 60, ELWYNN, 0.35, 0.55, 1 },
			{ quests[1].questID, quests[1].mapID, quests[1].x, quests[1].y, quests[1].numObjectives })
		assert.equals(62, quests[2].questID)
		assert.equals(64, C_QuestLog.GetQuestsOnMap(WESTFALL)[1].questID)
		assert.same({}, C_QuestLog.GetQuestsOnMap(1411))
	end)

	it("adds, updates and removes single quests", function()
		State.AddQuest(Candles())
		assert.same({ { "QUEST_ACCEPTED", 60 }, "QUEST_LOG_UPDATE" }, Seen())
		State.UpdateQuest(60, { isComplete = true, objectives = { { text = "Large Candle: 8/8", type = "item",
			finished = true, numFulfilled = 8, numRequired = 8 } } })
		assert.same({ { "UNIT_QUEST_LOG_CHANGED", "player" }, "QUEST_LOG_UPDATE" }, Seen())
		assert.is_true(C_QuestLog.IsComplete(60))
		assert.equals(8, C_QuestLog.GetQuestObjectives(60)[1].numFulfilled)
		State.RemoveQuest(60)
		assert.same({ { "QUEST_REMOVED", 60, false }, "QUEST_LOG_UPDATE" }, Seen())
		assert.is_false(C_QuestLog.IsOnQuest(60))
		assert.has_error(function() State.UpdateQuest(60, {}) end)
		assert.has_error(function() State.AddQuest({ questID = 1 }) end)
	end)

	it("hands quests in and keeps the completed ones", function()
		State.SetCompletedQuests({ 5, 3 })
		State.SetQuests({ Candles() })
		Seen()
		State.TurnInQuest(60)
		assert.same({ { "QUEST_TURNED_IN", 60, 450, 75 }, { "QUEST_REMOVED", 60, false }, "QUEST_LOG_UPDATE" }, Seen())
		assert.same({ 3, 5, 60 }, C_QuestLog.GetAllCompletedQuestIDs())
		assert.is_true(C_QuestLog.IsQuestFlaggedCompleted(60))
		assert.is_false(C_QuestLog.IsQuestFlaggedCompleted(62))
	end)

	it("watches accepted quests and fires watch changes", function()
		State.SetQuests({ Candles(), Mine(), Westfall() })
		Seen()
		assert.equals(2, C_QuestLog.GetNumQuestWatches())
		assert.equals(Enum.QuestWatchType.Automatic, C_QuestLog.GetQuestWatchType(60))
		assert.is_nil(C_QuestLog.GetQuestWatchType(64))
		assert.is_true(C_QuestLog.AddQuestWatch(64))
		assert.same({ { "QUEST_WATCH_LIST_CHANGED", 64, true } }, Seen())
		assert.equals(Enum.QuestWatchType.Manual, C_QuestLog.GetQuestWatchType(64))
		assert.equals(64, C_QuestLog.GetQuestIDForQuestWatchIndex(3))
		assert.is_true(C_QuestLog.RemoveQuestWatch(60))
		assert.same({ { "QUEST_WATCH_LIST_CHANGED", 60, false } }, Seen())
		assert.is_false(C_QuestLog.RemoveQuestWatch(60))
		assert.is_false(C_QuestLog.AddQuestWatch(99))
		assert.same({}, Seen())
		State.RemoveQuest(62)
		assert.equals(1, C_QuestLog.GetNumQuestWatches())
	end)

	it("super-tracks a quest or the user waypoint", function()
		State.SetQuests({ Candles() })
		Seen()
		C_SuperTrack.SetSuperTrackedQuestID(60)
		assert.same({ "SUPER_TRACKING_CHANGED" }, Seen())
		assert.equals(60, C_SuperTrack.GetSuperTrackedQuestID())
		assert.is_true(C_SuperTrack.IsSuperTrackingQuest())
		C_SuperTrack.SetSuperTrackedQuestID(60)
		assert.same({}, Seen())
		-- Without a user waypoint there is nothing to super-track.
		C_SuperTrack.SetSuperTrackedUserWaypoint(true)
		assert.same({}, Seen())
		C_Map.SetUserWaypoint(UiMapPoint.CreateFromCoordinates(ELWYNN, 0.5, 0.5))
		C_SuperTrack.SetSuperTrackedUserWaypoint(true)
		assert.same({ "SUPER_TRACKING_CHANGED" }, Seen())
		assert.equals(0, C_SuperTrack.GetSuperTrackedQuestID())
		assert.is_true(C_SuperTrack.IsSuperTrackingUserWaypoint())
		C_SuperTrack.SetSuperTrackedQuestID(60)
		assert.is_false(C_SuperTrack.IsSuperTrackingUserWaypoint())
		Seen()
		State.RemoveQuest(60)
		assert.same({ "SUPER_TRACKING_CHANGED", { "QUEST_REMOVED", 60, false }, "QUEST_LOG_UPDATE" }, Seen())
		assert.is_false(C_SuperTrack.IsSuperTrackingAnything())
	end)

	it("reads the selected quest's details and rewards", function()
		State.SetQuests({ Candles(), Mine() })
		C_QuestLog.SetSelectedQuest(60)
		assert.equals(60, C_QuestLog.GetSelectedQuest())
		assert.same({ "Bring me candles.", "Collect 8 Large Candles." }, { GetQuestLogQuestText() })
		assert.same({ "", "" }, { GetQuestLogQuestText(3) })
		assert.equals("Return to William Pestle.", GetQuestLogCompletionText())
		assert.is_nil(GetQuestLogCompletionText(3))
		assert.equals(1, GetNumQuestLogRewards())
		assert.same({ "Linen Cloth", 132889, 2, 1, true, 2589 }, { GetQuestLogRewardInfo(1) })
		assert.equals(2, GetNumQuestLogChoices())
		assert.same({ "Boots", 132539, 1, 2, true, 2 }, { GetQuestLogChoiceInfo(1) })
		assert.equals(75, GetQuestLogRewardMoney())
		assert.equals(450, GetQuestLogRewardXP())
		-- The reward readers take a questID too.
		assert.equals(0, GetNumQuestLogRewards(62))
		assert.equals(0, GetQuestLogRewardMoney(62))
		QuestLogPushQuest(2)
		assert.same({ 2 }, State.GetQuests().pushed)
	end)

	it("answers party members' quests", function()
		State.SetQuests({ Candles() })
		State.SetGroup({ members = { { name = "Ally", quests = { 60, 62 } }, { name = "Other" } } })
		assert.is_true(C_QuestLog.IsUnitOnQuest("player", 60))
		assert.is_false(C_QuestLog.IsUnitOnQuest("player", 62))
		assert.is_true(C_QuestLog.IsUnitOnQuest("party1", 62))
		assert.is_false(C_QuestLog.IsUnitOnQuest("party2", 60))
		Seen()
		State.SetUnitQuests("party2", { 60 })
		assert.same({ { "UNIT_QUEST_LOG_CHANGED", "party2" } }, Seen())
		assert.is_true(C_QuestLog.IsUnitOnQuest("party2", 60))
		assert.is_false(C_QuestLog.IsUnitOnQuest("party4", 60))
	end)

	it("builds the client's money string", function()
		local function Coin(name, amount, size)
			return ("%d|TInterface\\\\MoneyFrame\\\\UI-%sIcon:%d:%d:2:0|t"):format(amount, name, size, size)
		end
		assert.equals(Coin("Gold", 12, 0) .. " " .. Coin("Silver", 34, 0) .. " " .. Coin("Copper", 56, 0),
			C_CurrencyInfo.GetCoinTextureString(123456))
		assert.equals(Coin("Gold", 1, 14) .. " " .. Coin("Copper", 5, 14), C_CurrencyInfo.GetCoinTextureString(10005, 14))
		assert.equals(Coin("Copper", 0, 0), C_CurrencyInfo.GetCoinTextureString(0))
	end)
end)
