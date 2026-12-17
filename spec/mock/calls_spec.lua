local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock

describe("wowmock recorded calls", function()
	before_each(function()
		Mock.ClearExtensions()
		Mock.Install()
	end)

	it("lists every call with its arguments, nil arguments included", function()
		local frame = CreateFrame("Frame", nil, UIParent)
		frame:SetClampedToScreen(true)
		frame:SetAlpha(0.5)
		frame:SetClampedToScreen(false)
		local texture = frame:CreateTexture()
		texture:SetVertexOffset(1, nil, 2)
		assert.same({ { "SetClampedToScreen", true }, { "SetAlpha", 0.5 }, { "SetClampedToScreen", false } }, frame.__calls)
		assert.same({ "SetVertexOffset", 1, nil, 2 }, texture.__calls[#texture.__calls])
		assert.same({}, CreateFrame("Frame").__calls)
	end)

	it("appends later calls to the list a spec read, and to one it replaced", function()
		local frame = CreateFrame("Frame", nil, UIParent)
		frame:SetClampedToScreen(true)
		local calls = frame.__calls
		frame:SetClampedToScreen(false)
		assert.equals(calls, frame.__calls)
		assert.same({ "SetClampedToScreen", false }, calls[2])
		frame.__calls = {}
		frame:SetClampedToScreen(true)
		assert.same({ { "SetClampedToScreen", true } }, frame.__calls)
	end)
end)
