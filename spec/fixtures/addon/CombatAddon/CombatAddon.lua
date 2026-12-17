-- Moves a frame from addon code, so the client blames this addon when the
-- move is blocked in combat.
local _, ns = ...

function ns.Move(frame)
	frame:ClearAllPoints()
	frame:SetPoint("CENTER")
end
