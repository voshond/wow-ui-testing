local addonName, ns = ...

LintAddonDB = LintAddonDB or {}
LintAddonCharDB = {}
SLASH_LINTADDON1 = "/lint"
local lib = LibStub("LibThing")

local frame = CreateFrame("Frame", nil, UIParent)
frame:SetScript("OnEvent", function()
	print(ACCEPT, NORMAL_FONT_COLOR, C_Map.GetBestMapForUnit("player"), Enum.PowerType.Mana)
	LeakedState = true
	return UnknownHelper(lib, ns, addonName, string.format("%d", 1))
end)
