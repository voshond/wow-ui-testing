--[[
The player's quest log for scenarios: the quests and their headers,
objectives, map positions, details and rewards, the watch list, the
super-tracked quest, the quests handed in and the quests in party members'
logs. The setters extend wowmock/state.lua's State (Mock.State) and fire the
events the client fires; C_QuestLog, C_SuperTrack and the client's quest log
functions (GetQuestLink, GetQuestLogRewardInfo, ...) read the same state.

	local State = require("wowmock.state")
	State.SetQuests({
		{ questID = 60, title = "Kobold Candles", level = 7, header = "Elwynn Forest",
			uiMapID = 1429, x = 0.35, y = 0.55,
			objectives = { { text = "Large Candle: 3/8", type = "item", numFulfilled = 3, numRequired = 8 } } },
	})                                                   -- QUEST_ACCEPTED(60), QUEST_LOG_UPDATE
	State.UpdateQuest(60, { isComplete = true })         -- UNIT_QUEST_LOG_CHANGED("player"), QUEST_LOG_UPDATE
	State.TurnInQuest(60)                                -- QUEST_TURNED_IN, QUEST_REMOVED, QUEST_LOG_UPDATE

A quest record: questID and title, then any of level, difficultyLevel (its
level by default), suggestedGroup, frequency, header (the log's header it sits
under), isComplete, isFailed, isHidden, isTask, isBounty, isStory, isScaling,
isAutoComplete, campaignID, classification (Enum.QuestClassification, Normal
by default), tag (QuestTagInfo), isTrivial (else from the levels), pushable,
canAbandon (true by default), watched (false keeps it off the watch list),
objectives (QuestObjectiveInfo records), uiMapID, x and y (where it shows on
that map), description, objectivesText, completionText, rewards and choices
({ name, texture, count, quality, isUsable, itemID } each), money and xp.

Mock.Install gives an empty log, no watches, nothing super-tracked and no
quests handed in.
]]
local State = require("wowmock.state")

local Quests = {}

local Mock -- the mock this state is installed into (Quests.Install)
local log -- quest records in log order
local watches -- questID -> Enum.QuestWatchType
local completed -- questID -> true: handed in
local selected -- the selected questID, 0 for none
local abandon -- the questID C_QuestLog.SetAbandonQuest took, 0 for none
local poiMapID -- the map C_QuestLog.SetMapForQuestPOIs set, or nil
local collapsed -- header title -> true: collapsed (CollapseQuestHeader)
local superTracked -- { questID, userWaypoint }
local pushed -- questLogIndex arguments QuestLogPushQuest got, in order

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

local function Find(questID)
	for index, quest in ipairs(log) do
		if quest.questID == questID then return quest, index end
	end
end

local function Check(quest)
	assert(type(quest) == "table" and type(quest.questID) == "number" and type(quest.title) == "string",
		"a quest needs a questID and a title")
	return Copy(quest)
end

-- Log rows ---------------------------------------------------------------------

-- The log as the client indexes it: each header (in the order of its first
-- quest) followed by its quests in log order; quests without a header first.
local function Rows()
	local rows, order, under = {}, {}, {}
	for _, quest in ipairs(log) do
		if quest.header then
			if not under[quest.header] then
				under[quest.header] = {}
				order[#order + 1] = quest.header
			end
			table.insert(under[quest.header], quest)
		else
			rows[#rows + 1] = { quest = quest }
		end
	end
	for _, header in ipairs(order) do
		rows[#rows + 1] = { header = header }
		for _, quest in ipairs(under[header]) do rows[#rows + 1] = { quest = quest } end
	end
	return rows
end

local function IndexOf(questID)
	for index, row in ipairs(Rows()) do
		if row.quest and row.quest.questID == questID then return index end
	end
end

local function QuestAt(questLogIndex)
	local row = Rows()[questLogIndex]
	return row and row.quest
end

local function DifficultyLevel(quest)
	return quest.difficultyLevel or quest.level or 0
end

local function Classification(quest)
	return quest and quest.classification or Enum.QuestClassification.Normal
end

-- QuestInfo, as C_QuestLog.GetInfo returns it.
local function Info(row, questLogIndex)
	local quest = row.quest or {}
	local isOnMap = quest.uiMapID ~= nil
	if row.header then
		-- A header is on the map C_QuestLog.SetMapForQuestPOIs set when one of its quests is.
		isOnMap = false
		for _, logged in ipairs(log) do
			if logged.header == row.header and poiMapID and logged.uiMapID == poiMapID then isOnMap = true end
		end
	end
	return {
		title = row.header or quest.title, questLogIndex = questLogIndex, questID = quest.questID or 0,
		campaignID = quest.campaignID, level = quest.level or 0, difficultyLevel = DifficultyLevel(quest),
		suggestedGroup = quest.suggestedGroup or 0, frequency = quest.frequency, isHeader = row.header ~= nil,
		useMinimalHeader = false, sortAsNormalQuest = false, isCollapsed = row.header ~= nil and collapsed[row.header] == true,
		startEvent = false,
		isTask = quest.isTask == true, isBounty = quest.isBounty == true, isStory = quest.isStory == true,
		isScaling = quest.isScaling == true, isOnMap = isOnMap, hasLocalPOI = isOnMap,
		isHidden = quest.isHidden == true, isAutoComplete = quest.isAutoComplete == true,
		overridesSortOrder = false, readyForTranslation = true, isInternalOnly = false, isAbandonOnDisable = false,
		questClassification = Classification(row.quest),
	}
end

-- Setters ----------------------------------------------------------------------

local function Accept(quest)
	if quest.watched ~= false then watches[quest.questID] = Enum.QuestWatchType.Automatic end
	quest.watched = nil
end

local function Drop(questID)
	watches[questID] = nil
	if superTracked.questID == questID then
		superTracked.questID = 0
		Fire("SUPER_TRACKING_CHANGED")
	end
end

--[[
Replaces the log with `quests` (quest records, in log order). Quests new to
the log fire QUEST_ACCEPTED(questID), quests gone QUEST_REMOVED(questID,
false), then QUEST_LOG_UPDATE once. New quests join the watch list as the
client's autoQuestWatch does, unless their `watched` is false.
]]
function State.SetQuests(quests)
	assert(type(quests) == "table", "State.SetQuests(quests)")
	local new, kept = {}, {}
	for index, quest in ipairs(quests) do new[index] = Check(quest) end
	for _, quest in ipairs(new) do kept[quest.questID] = true end
	local old = log
	log = new
	for _, quest in ipairs(old) do
		if not kept[quest.questID] then
			Drop(quest.questID)
			Fire("QUEST_REMOVED", quest.questID, false)
		end
	end
	for _, quest in ipairs(new) do
		local known = false
		for _, previous in ipairs(old) do known = known or previous.questID == quest.questID end
		if known then
			quest.watched = nil
		else
			Accept(quest)
			Fire("QUEST_ACCEPTED", quest.questID)
		end
	end
	Fire("QUEST_LOG_UPDATE")
end

-- Adds a quest at the end of the log: QUEST_ACCEPTED(questID), QUEST_LOG_UPDATE.
function State.AddQuest(quest)
	quest = Check(quest)
	assert(not Find(quest.questID), "quest " .. quest.questID .. " is in the log already")
	log[#log + 1] = quest
	Accept(quest)
	Fire("QUEST_ACCEPTED", quest.questID)
	Fire("QUEST_LOG_UPDATE")
end

--[[
Changes fields of a quest in the log (objectives, isComplete, rewards, ...;
a table field is replaced whole): UNIT_QUEST_LOG_CHANGED("player"), then
QUEST_LOG_UPDATE.
]]
function State.UpdateQuest(questID, fields)
	local quest = assert(Find(questID), "no quest " .. tostring(questID) .. " in the log")
	assert(fields.questID == nil or fields.questID == questID, "UpdateQuest cannot change a questID")
	assert(fields.watched == nil, "UpdateQuest: watch with C_QuestLog.AddQuestWatch")
	for key, value in pairs(Copy(fields)) do quest[key] = value end
	Fire("UNIT_QUEST_LOG_CHANGED", "player")
	Fire("QUEST_LOG_UPDATE")
end

-- Takes a quest out of the log (abandoned or failed): QUEST_REMOVED(questID,
-- false), QUEST_LOG_UPDATE. A super-tracked quest stops being tracked first
-- (SUPER_TRACKING_CHANGED).
function State.RemoveQuest(questID)
	local _, index = Find(questID)
	assert(index, "no quest " .. tostring(questID) .. " in the log")
	table.remove(log, index)
	Drop(questID)
	Fire("QUEST_REMOVED", questID, false)
	Fire("QUEST_LOG_UPDATE")
end

-- Hands a quest in: QUEST_TURNED_IN(questID, xp, money), then as
-- RemoveQuest. The quest counts as completed from then on.
function State.TurnInQuest(questID)
	local quest = assert(Find(questID), "no quest " .. tostring(questID) .. " in the log")
	completed[questID] = true
	Fire("QUEST_TURNED_IN", questID, quest.xp or 0, quest.money or 0)
	State.RemoveQuest(questID)
end

-- The quests handed in before the scenario starts (questIDs). Fires nothing.
function State.SetCompletedQuests(questIDs)
	assert(type(questIDs) == "table", "State.SetCompletedQuests(questIDs)")
	completed = {}
	for _, questID in ipairs(questIDs) do completed[questID] = true end
end

-- The quests (questIDs) in the log of the unit behind `unit` ("party1"), for
-- C_QuestLog.IsUnitOnQuest: UNIT_QUEST_LOG_CHANGED(unit). A State.SetGroup
-- member's `quests` field sets them too.
function State.SetUnitQuests(unit, questIDs)
	assert(type(unit) == "string" and type(questIDs) == "table", "State.SetUnitQuests(unit, questIDs)")
	local record = assert(State.Get(unit), "no unit behind " .. unit)
	record.quests = Copy(questIDs)
	Fire("UNIT_QUEST_LOG_CHANGED", unit:lower())
end

-- The log, watches, super-tracking, completed quests and pushes, for checks in specs.
function State.GetQuests()
	local completedIDs = {}
	for questID in pairs(completed) do completedIDs[#completedIDs + 1] = questID end
	table.sort(completedIDs)
	return Copy({ log = log, watches = watches, completed = completedIDs, selected = selected,
		superTracked = superTracked, pushed = pushed })
end

-- Readers ----------------------------------------------------------------------

-- The quest a detail reader asks about: `questID`, else the selected quest.
local function Detail(questID)
	return Find(questID or selected) or {}
end

local function RewardInfo(list, index)
	local reward = (list or {})[index]
	if reward then
		return reward.name, reward.texture, reward.count or 1, reward.quality or 1, reward.isUsable ~= false,
			reward.itemID
	end
end

local function IsOnQuest(unit, questID)
	local record = State.Get(unit)
	if not record then return false end
	if record == State.Get("player") then return Find(questID) ~= nil end
	for _, id in ipairs(record.quests or {}) do
		if id == questID then return true end
	end
	return false
end

local function WatchedQuests()
	local list = {}
	for _, row in ipairs(Rows()) do
		if row.quest and watches[row.quest.questID] then list[#list + 1] = row.quest.questID end
	end
	return list
end

local function SetSuperTracked(questID, userWaypoint)
	if questID == superTracked.questID and userWaypoint == superTracked.userWaypoint then return end
	superTracked.questID, superTracked.userWaypoint = questID, userWaypoint
	Fire("SUPER_TRACKING_CHANGED")
end

-- The client's money string: gold, silver and copper with their icons, the
-- empty ones left out (copper alone for 0), as Blizzard's GetMoneyString builds it.
local function CoinTextureString(amount, fontHeight)
	local size = fontHeight or 0
	local gold = math.floor(amount / (COPPER_PER_SILVER * SILVER_PER_GOLD))
	local silver = math.floor(amount / COPPER_PER_SILVER) % SILVER_PER_GOLD
	local copper = amount % COPPER_PER_SILVER
	local parts = {}
	if gold > 0 then parts[#parts + 1] = GOLD_AMOUNT_TEXTURE:format(gold, size, size) end
	if silver > 0 then parts[#parts + 1] = SILVER_AMOUNT_TEXTURE:format(silver, size, size) end
	if copper > 0 or #parts == 0 then parts[#parts + 1] = COPPER_AMOUNT_TEXTURE:format(copper, size, size) end
	return table.concat(parts, " ")
end

local function InstallReaders()
	_G.C_QuestLog = {
		GetNumQuestLogEntries = function() return #Rows(), #log end,
		GetInfo = function(questLogIndex)
			local row = Rows()[questLogIndex]
			return row and Info(row, questLogIndex)
		end,
		GetLogIndexForQuestID = IndexOf,
		GetQuestIDForLogIndex = function(questLogIndex)
			local quest = QuestAt(questLogIndex)
			return quest and quest.questID
		end,
		GetTitleForQuestID = function(questID)
			local quest = Find(questID)
			return quest and quest.title
		end,
		IsOnQuest = function(questID) return Find(questID) ~= nil end,
		IsComplete = function(questID) return Detail(questID).isComplete == true end,
		IsFailed = function(questID) return Detail(questID).isFailed == true end,
		GetQuestObjectives = function(questID)
			local objectives = {}
			for index, objective in ipairs(Detail(questID).objectives or {}) do
				objectives[index] = { text = objective.text or "", type = objective.type or "monster",
					finished = objective.finished == true, numFulfilled = objective.numFulfilled or 0,
					numRequired = objective.numRequired or 0, objectiveType = objective.objectiveType }
			end
			return objectives
		end,
		GetQuestDifficultyLevel = function(questID) return DifficultyLevel(Detail(questID)) end,
		-- Trivial (grey) when the player is more levels above it than UnitQuestTrivialLevelRange.
		IsQuestTrivial = function(questID)
			local quest = Find(questID)
			if not quest then return false end
			if quest.isTrivial ~= nil then return quest.isTrivial == true end
			return UnitLevel("player") - DifficultyLevel(quest) > UnitQuestTrivialLevelRange("player")
		end,
		GetQuestTagInfo = function(questID) return Copy(Detail(questID).tag) end,
		GetSuggestedGroupSize = function(questID) return Detail(questID).suggestedGroup or 0 end,
		-- Only the quests whose uiMapID is the map: the mock does not carry them up to parent maps.
		GetQuestsOnMap = function(uiMapID)
			local quests = {}
			for _, quest in ipairs(log) do
				if quest.uiMapID == uiMapID and not quest.isHidden then
					quests[#quests + 1] = { questID = quest.questID, mapID = uiMapID, x = quest.x or 0, y = quest.y or 0,
						numObjectives = #(quest.objectives or {}), questTagType = quest.tag and quest.tag.tagID,
						isQuestStart = false, isDaily = quest.frequency == Enum.QuestFrequency.Daily,
						isCombatAllyQuest = false, isMeta = Classification(quest) == Enum.QuestClassification.Meta }
				end
			end
			return quests
		end,
		AddQuestWatch = function(questID)
			if not Find(questID) then return false end
			if watches[questID] then
				watches[questID] = Enum.QuestWatchType.Manual
				return true
			end
			if #WatchedQuests() >= Constants.QuestWatchConsts.MAX_QUEST_WATCHES then return false end
			watches[questID] = Enum.QuestWatchType.Manual
			Fire("QUEST_WATCH_LIST_CHANGED", questID, true)
			return true
		end,
		RemoveQuestWatch = function(questID)
			if not watches[questID] then return false end
			watches[questID] = nil
			Fire("QUEST_WATCH_LIST_CHANGED", questID, false)
			return true
		end,
		GetQuestWatchType = function(questID) return watches[questID] end,
		GetNumQuestWatches = function() return #WatchedQuests() end,
		GetQuestIDForQuestWatchIndex = function(questWatchIndex) return WatchedQuests()[questWatchIndex] end,
		IsPushableQuest = function(questID) return Detail(questID).pushable == true end,
		CanAbandonQuest = function(questID)
			local quest = Find(questID)
			return quest ~= nil and quest.canAbandon ~= false
		end,
		IsUnitOnQuest = IsOnQuest,
		GetAllCompletedQuestIDs = function() return State.GetQuests().completed end,
		IsQuestFlaggedCompleted = function(questID) return completed[questID] == true end,
		GetSelectedQuest = function() return selected end,
		-- Selecting fires nothing in the client.
		SetSelectedQuest = function(questID) selected = questID end,
		GetMaxNumQuestsCanAccept = function()
			return Constants.QuestLogConstsMainlineCamelot.MAXIMUM_NUM_QUESTS_LOG_CAN_ACCEPT
		end,
		GetNumQuestObjectives = function(questID) return #(Detail(questID).objectives or {}) end,
		ReadyForTurnIn = function(questID) return Detail(questID).isComplete == true end,
		IsRepeatableQuest = function(questID) return Detail(questID).frequency ~= nil end,
		-- The client has every quest's data: it answers on the next frame.
		RequestLoadQuestByID = function(questID)
			C_Timer.After(0, function() Fire("QUEST_DATA_LOAD_RESULT", questID, true) end)
		end,
		GetHeaderIndexForQuest = function(questID)
			local header
			for index, row in ipairs(Rows()) do
				if row.header then header = index end
				if row.quest and row.quest.questID == questID then return row.quest.header and header or nil end
			end
		end,
		-- The quest the abandon dialog asks about; abandoning goes through State.RemoveQuest.
		GetAbandonQuest = function() return abandon end,
		SetAbandonQuest = function() abandon = selected end,
		GetAbandonQuestItems = function() return {} end,
		GetQuestAdditionalHighlights = function() return 0, false, false, false, false end,
		GetQuestDetailsTheme = function() return nil end,
		GetQuestLogPortraitGiver = function() return nil end,
		DoesQuestAwardReputationWithFaction = function() return false end,
		GetRequiredMoney = function(questID) return Detail(questID).requiredMoney or 0 end,
		-- The quests are plain ones: no world quest, threat, calling, bounty or account quest.
		IsQuestTask = function() return false end,
		IsWorldQuest = function() return false end,
		IsQuestBounty = function() return false end,
		IsEliteQuest = function(questID)
			local tag = Detail(questID).tag
			return tag ~= nil and tag.isElite == true
		end,
		QuestCanHaveWarModeBonus = function() return false end,
		QuestContainsFirstTimeRepBonusForPlayer = function() return false end,
		GetQuestRewardCurrencies = function() return {} end,
		AddWorldQuestWatch = function() return false end,
		RemoveWorldQuestWatch = function() return false end,
		IsThreatQuest = function() return false end,
		IsQuestCalling = function() return false end,
		IsAccountQuest = function() return false end,
		IsQuestReplayable = function() return false end,
		IsQuestDisabledForSession = function() return false end,
		IsQuestFlaggedCompletedOnAccount = function() return false end,
		QuestIgnoresAccountCompletedFiltering = function() return false end,
		IsQuestCriteriaForBounty = function() return false end,
		HasActiveThreats = function() return false end,
		GetActiveThreatMaps = function() return {} end,
		GetBountiesForMapID = function() return nil end,
		GetBountySetInfoForMapID = function() return nil end,
		GetZoneStoryInfo = function() return nil end,
		-- No quest leads through waypoints to its goal.
		GetNextWaypoint = function() return nil end,
		GetNextWaypointForMap = function() return nil end,
		GetNextWaypointText = function() return nil end,
		-- The map QuestMapUpdateAllQuests counts the quests of.
		SetMapForQuestPOIs = function(uiMapID) poiMapID = uiMapID end,
		UpdateCampaignHeaders = function() end,
		-- Stand-in: the log's size, hidden quests included, is the accept limit too.
		GetMaxNumQuests = function()
			return Constants.QuestLogConstsMainlineCamelot.MAXIMUM_NUM_QUESTS_LOG_CAN_ACCEPT
		end,
	}

	-- The selected quest's details; the reward readers also take a questID.
	_G.GetQuestLogQuestText = function(questLogIndex)
		local quest = questLogIndex and QuestAt(questLogIndex) or Detail()
		return quest.description or "", quest.objectivesText or ""
	end
	_G.GetQuestLogCompletionText = function(questLogIndex)
		local quest = questLogIndex and QuestAt(questLogIndex) or Detail()
		return quest.completionText
	end
	_G.GetNumQuestLogRewards = function(questID) return #(Detail(questID).rewards or {}) end
	_G.GetQuestLogRewardInfo = function(index, questID) return RewardInfo(Detail(questID).rewards, index) end
	_G.GetNumQuestLogChoices = function(questID) return #(Detail(questID).choices or {}) end
	_G.GetQuestLogChoiceInfo = function(index, questID) return RewardInfo(Detail(questID).choices, index) end
	_G.GetQuestLogRewardMoney = function(questID) return Detail(questID).money or 0 end
	_G.GetQuestLogRewardXP = function(questID) return Detail(questID).xp or 0 end
	_G.GetQuestLogIndexByID = IndexOf
	-- The quest POIs of the SetMapForQuestPOIs map: how many quests are on it.
	_G.QuestMapUpdateAllQuests = function()
		return poiMapID and #C_QuestLog.GetQuestsOnMap(poiMapID) or 0
	end
	_G.QuestPOIUpdateIcons = function() end
	-- Collapses or expands the header at a log index (0: every header). Stand-in:
	-- its quests stay in the log's rows, and no QUEST_LOG_UPDATE follows.
	local function SetCollapsed(questLogIndex, isCollapsed)
		for index, row in ipairs(Rows()) do
			if row.header and (questLogIndex == 0 or index == questLogIndex) then collapsed[row.header] = isCollapsed or nil end
		end
	end
	_G.CollapseQuestHeader = function(questLogIndex) SetCollapsed(questLogIndex, true) end
	_G.ExpandQuestHeader = function(questLogIndex) SetCollapsed(questLogIndex, false) end
	-- The log keeps its order: the client's sorts change nothing here.
	_G.SortQuestSortTypes = function() end
	_G.SortQuests = function() end
	-- Tutorials seen, by ID: Mock.tutorialFlags[id] = true flags one.
	_G.IsTutorialFlagged = function(tutorialID) return Mock.tutorialFlags[tutorialID] == true end
	_G.FlagTutorial = function(tutorialID) Mock.tutorialFlags[tutorialID] = true end
	-- The client has every quest's data at hand: nothing loads later.
	_G.HaveQuestData = function() return true end
	_G.HaveQuestRewardData = function() return true end
	-- A log entry's objectives, the legacy way: text, type, finished.
	_G.GetNumQuestLeaderBoards = function(questLogIndex)
		local quest = questLogIndex and QuestAt(questLogIndex) or Detail()
		return #(quest.objectives or {})
	end
	_G.GetQuestLogLeaderBoard = function(index, questLogIndex)
		local quest = questLogIndex and QuestAt(questLogIndex) or Detail()
		local objective = (quest.objectives or {})[index]
		if objective then return objective.text or "", objective.type or "monster", objective.finished == true end
	end
	_G.GetQuestLink = function(questID)
		local quest = Find(questID)
		if quest then return ("|cffffff00|Hquest:%d:%d|h[%s]|h|r"):format(questID, quest.level or 0, quest.title) end
	end
	_G.GetQuestUiMapID = function(questID) return Detail(questID).uiMapID or 0 end
	-- Records the share: State.GetQuests().pushed.
	_G.QuestLogPushQuest = function(questLogIndex) pushed[#pushed + 1] = questLogIndex end

	_G.C_SuperTrack = {
		GetSuperTrackedQuestID = function() return superTracked.questID end,
		SetSuperTrackedQuestID = function(questID) SetSuperTracked(questID, false) end,
		-- Only a user waypoint (C_Map.SetUserWaypoint) can be super-tracked.
		SetSuperTrackedUserWaypoint = function(superTrack)
			if superTrack and not C_Map.HasUserWaypoint() then return end
			SetSuperTracked(superTrack and 0 or superTracked.questID, superTrack == true)
		end,
		IsSuperTrackingQuest = function() return superTracked.questID ~= 0 end,
		IsSuperTrackingUserWaypoint = function() return superTracked.userWaypoint end,
		IsSuperTrackingAnything = function() return superTracked.questID ~= 0 or superTracked.userWaypoint end,
		ClearAllSuperTracked = function() SetSuperTracked(0, false) end,
		-- Only quests and the user waypoint: no map pin, vignette, content or corpse.
		GetHighestPrioritySuperTrackingType = function()
			if superTracked.userWaypoint then return Enum.SuperTrackingType.UserWaypoint end
			if superTracked.questID ~= 0 then return Enum.SuperTrackingType.Quest end
		end,
		GetSuperTrackedMapPin = function() return nil end,
		GetSuperTrackedVignette = function() return nil end,
		GetSuperTrackedContent = function() return nil end,
		IsSuperTrackingMapPin = function() return false end,
		IsSuperTrackingContent = function() return false end,
		IsSuperTrackingCorpse = function() return false end,
		-- The mock keeps no map pin, vignette or content target: tracking one
		-- only stops tracking a quest or the waypoint.
		SetSuperTrackedMapPin = function() SetSuperTracked(0, false) end,
		SetSuperTrackedVignette = function() SetSuperTracked(0, false) end,
		SetSuperTrackedContent = function() SetSuperTracked(0, false) end,
		ClearSuperTrackedMapPin = function() end,
		GetSuperTrackedItemName = function() return nil end,
	}
	_G.C_QuestInfoSystem = {
		GetQuestClassification = function(questID) return Classification(Find(questID)) end,
		GetQuestHasShortExpirationWarning = function() return false end,
		HasQuestRewardCurrencies = function() return false end,
		GetQuestLogRewardFavor = function() return 0 end,
	}
	-- How hard a quest is for the player, by its difficulty level, as
	-- GetCreatureDifficultyColor grades levels.
	_G.C_PlayerInfo = _G.C_PlayerInfo or {}
	C_PlayerInfo.GetContentDifficultyQuestForPlayer = function(questID)
		local D = Enum.RelativeContentDifficulty
		local levelDiff = DifficultyLevel(Detail(questID)) - UnitLevel("player")
		if levelDiff >= 5 then return D.Impossible end
		if levelDiff >= 3 then return D.Difficult end
		if levelDiff >= -4 then return D.Fair end
		if -levelDiff <= UnitQuestTrivialLevelRange("player") then return D.Easy end
		return D.Trivial
	end
	C_PlayerInfo.IsPlayerNPERestricted = function() return false end
	-- Forever has no covenant callings: a request finds none and fires nothing.
	_G.C_CovenantCallings = {
		AreCallingsUnlocked = function() return false end,
		RequestCallings = function() end,
	}
	-- No party quest session (Blizzard's quest log asks).
	_G.C_QuestSession = { Exists = function() return false end, CanStart = function() return false end }
	_G.C_CurrencyInfo = _G.C_CurrencyInfo or {}
	C_CurrencyInfo.GetCoinTextureString = CoinTextureString
	-- No currencies: quests reward items, money and XP only.
	C_CurrencyInfo.GetCurrencyInfo = function() return nil end
	C_CurrencyInfo.IsCurrencyContainer = function() return false end
	C_CurrencyInfo.GetFactionGrantedByCurrency = function() return nil end
	C_CurrencyInfo.DoesWarModeBonusApply = function() return false end
end

-- Resets the quest log for `mock` (Mock.Install): no quests, watches,
-- super-tracking or completed quests.
function Quests.Install(mock)
	Mock = mock
	log, watches, completed, selected, abandon, pushed, poiMapID, collapsed = {}, {}, {}, 0, 0, {}, nil, {}
	superTracked = { questID = 0, userWaypoint = false }
	Mock.tutorialFlags = {}
	InstallReaders()
end

return Quests
