local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock

describe("wowmock reinstall", function()
	before_each(function()
		Mock.ClearExtensions()
		Mock.Install()
		Mock.InstallUI()
	end)

	it("frees the previous client, named widgets included", function()
		local old = setmetatable({}, { __mode = "v" })
		-- In its own function, so no register of this one keeps the old UIParent.
		local function Build()
			old.parent = UIParent
			CreateFrame("Frame", "InstallSpecNamedFrame", UIParent):CreateTexture("InstallSpecNamedTexture")
		end
		Build()
		Mock.Install()
		assert.is_nil(rawget(_G, "InstallSpecNamedFrame"))
		assert.is_nil(rawget(_G, "InstallSpecNamedTexture"))
		collectgarbage("collect")
		assert.is_nil(old.parent, "the previous UIParent is still reachable")
	end)

	it("keeps a global the spec put in place of a named widget", function()
		CreateFrame("Frame", "InstallSpecReplaced", UIParent)
		local replacement = {}
		_G.InstallSpecReplaced = replacement
		Mock.Install()
		assert.equals(replacement, rawget(_G, "InstallSpecReplaced"))
		_G.InstallSpecReplaced = nil
	end)
end)
