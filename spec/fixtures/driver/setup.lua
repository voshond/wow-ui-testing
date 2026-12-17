local Mock = require("wowmock")
local Loader = require("wowmock.loader")

-- Loads the fixture addon on a fresh client; the panel is the default frame.
return function()
	Mock.ClearExtensions()
	Mock.Extend("DriverAddon", { globals = { "DriverAddonPanel", "SLASH_DRIVERADDON1" } })
	Mock.Install()
	Mock.InstallUI()
	local ns = Loader.LoadToc("spec/fixtures/addon/DriverAddon/DriverAddon.toc", "DriverAddon")
	return ns, ns.panel
end
