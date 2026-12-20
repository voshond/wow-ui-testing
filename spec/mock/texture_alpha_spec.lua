local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock

-- The client keeps one alpha per texture (Forever 1.60.1.71542, FramesUI_Gallery lab).
describe("wowmock texture alpha", function()
	local frame, texture

	before_each(function()
		Mock.ClearExtensions()
		Mock.Install()
		frame = CreateFrame("Frame", nil, UIParent)
		texture = frame:CreateTexture()
	end)

	local function VertexAlpha(region) return select(4, region:GetVertexColor()) end

	it("lets the vertex colour's alpha replace SetAlpha", function()
		texture:SetAlpha(0.25)
		texture:SetVertexColor(1, 0.5, 0, 0.75)
		assert.equals(0.75, texture:GetAlpha())
		assert.equals(0.75, VertexAlpha(texture))
	end)

	it("lets SetAlpha replace the vertex colour's alpha", function()
		texture:SetVertexColor(1, 0.5, 0, 0.75)
		texture:SetAlpha(0.25)
		assert.equals(0.25, texture:GetAlpha())
		assert.same({ 1, 0.5, 0, 0.25 }, { texture:GetVertexColor() })
	end)

	it("keeps the alpha when the colour has none", function()
		texture:SetAlpha(0.25)
		texture:SetVertexColor(1, 0.5, 0)
		assert.equals(0.25, texture:GetAlpha())
		assert.equals(0.25, VertexAlpha(texture))
	end)

	it("keeps a secret vertex alpha secret as the texture's alpha", function()
		texture:SetAlpha(0.25)
		texture:SetVertexColor(1, 1, 1, Mock.Secret(0.75))
		assert.is_true(Mock.IsSecret(texture:GetAlpha()))
		assert.is_true(Mock.IsSecret(VertexAlpha(texture)))
		assert.equals(0.75, texture:GetAlpha().secretValue)
	end)

	it("keeps a secret SetAlpha secret as the vertex colour's alpha", function()
		texture:SetVertexColor(1, 1, 1, 0.75)
		texture:SetAlpha(Mock.Secret(0.25))
		assert.is_true(Mock.IsSecret(texture:GetAlpha()))
		assert.is_true(Mock.IsSecret(VertexAlpha(texture)))
		assert.equals(0.25, VertexAlpha(texture).secretValue)
	end)

	it("keeps a frame's alpha apart from other regions", function()
		local text = frame:CreateFontString()
		text:SetAlpha(0.5)
		text:SetVertexColor(1, 1, 1, 0.75)
		assert.equals(0.5, text:GetAlpha())
		frame:SetAlpha(0.25)
		assert.equals(0.25, frame:GetAlpha())
		assert.equals(1, texture:GetAlpha())
	end)
end)
