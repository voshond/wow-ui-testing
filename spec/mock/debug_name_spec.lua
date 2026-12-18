local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock

describe("Region:GetDebugName", function()
	before_each(function()
		Mock.Install()
	end)

	it("names a region by its global name, else its parent's and its key", function()
		local panel = CreateFrame("Frame", "DebugNamePanel", UIParent)
		panel.Close = CreateFrame("Button", nil, panel)
		panel.Close.Icon = panel.Close:CreateTexture()
		assert.equals("DebugNamePanel", panel:GetDebugName())
		assert.equals("DebugNamePanel.Close", panel.Close:GetDebugName())
		assert.equals("DebugNamePanel.Close.Icon", panel.Close.Icon:GetDebugName())
	end)

	it("gives anonymous regions a string, the same each call", function()
		local panel = CreateFrame("Frame", "DebugNameParent", UIParent)
		local child = panel:CreateFontString()
		local orphan = CreateFrame("Frame")
		assert.is_not_nil(child:GetDebugName():find("^DebugNameParent%.%x+$"), child:GetDebugName())
		assert.equals(child:GetDebugName(), child:GetDebugName())
		assert.is_not_nil(orphan:GetDebugName():find("^%x+$"), orphan:GetDebugName())
		for _, region in ipairs({ Minimap:GetChildren() }) do assert.equals("string", type(region:GetDebugName())) end
	end)
end)
