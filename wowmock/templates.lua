--[[
Blizzard templates whose content Lua addons rely on and that the addons
Mock.Install loads don't define, as Mock.templates builders (Mock.Install
registers them).

GameTooltipTemplate (Blizzard_GameTooltip/Mainline/GameTooltip.xml): Blizzard's
SharedTooltipTemplate (its NineSlice and backdrop style) without
GameTooltipDataMixin, whose tooltip data comes from the engine.

CooldownFrameTemplate (Blizzard_FrameXMLUtil/Mainline/Cooldown.xml): its parent's
size, a black swipe at 0.64 alpha and the action bar's edge texture. Unlike the
client it starts shown, as the mock's cooldowns did before it.
]]
local Mock = require("wowmock")

local function GameTooltip(frame)
	Mock.ApplyTemplates(frame, "SharedTooltipTemplate")
end

local function CooldownFrame(frame)
	frame:SetAllPoints()
	frame:SetSwipeColor(0, 0, 0, 0.64)
	frame:SetEdgeTexture("Interface\\Cooldown\\UI-HUD-ActionBar-SecondaryCooldown")
end

return function()
	Mock.templates.GameTooltipTemplate = GameTooltip
	Mock.templates.CooldownFrameTemplate = CooldownFrame
end
