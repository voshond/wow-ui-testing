-- Finds its own folder from the call stack, as addons that ship media do.
local function Here()
	return debugstack(1, 1, 0), debugstack(2, 1, 0)
end
StackAddonFirst, StackAddonCaller = Here()
StackAddonFolder = debugstack(1, 1, 0):match("AddOns[\\/](.-)[\\/]Core[\\/]Init%.lua")
