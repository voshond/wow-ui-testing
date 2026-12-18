local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock

describe("button texture slots", function()
	before_each(function()
		Mock.Install()
	end)

	it("fills each slot's texture from an atlas", function()
		local button = CreateFrame("Button", nil, UIParent)
		for _, slot in ipairs({ "Normal", "Pushed", "Highlight", "Disabled" }) do
			button["Set" .. slot .. "Atlas"](button, "common-dropdown-a-button")
			local texture = button["Get" .. slot .. "Texture"](button)
			assert.equals("common-dropdown-a-button", texture:GetAtlas())
		end
		button:GetNormalTexture():SetVertexColor(1, 0, 0)
		assert.equals("HIGHLIGHT", button:GetHighlightTexture():GetDrawLayer())
	end)

	it("keeps the highlight's blend mode", function()
		local button = CreateFrame("Button", nil, UIParent)
		button:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
		assert.equals("ADD", button:GetHighlightTexture():GetBlendMode())
		button:SetHighlightAtlas("common-dropdown-a-button", "BLEND")
		assert.equals("BLEND", button:GetHighlightTexture():GetBlendMode())
	end)
end)
