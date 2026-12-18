local Helpers = require("spec.mock.helpers")
local Text = require("wowproof.text")
local GameFonts = require("wowproof.sources.game_fonts")

local Mock = Helpers.Mock
local FRIZ = GameFonts.Default() and GameFonts.Default()([[Fonts\FRIZQT__.TTF]])

describe("wowmock font string metrics", function()
	local frame, text

	before_each(function()
		Mock.ClearExtensions()
		Mock.Install()
		Mock.textScale, Mock.fontFile = 1, nil
		frame = CreateFrame("Frame", nil, UIParent)
		text = frame:CreateFontString(nil, "ARTWORK", "GameFontNormalSmall")
	end)

	local function Measured(value, options)
		options = options or {}
		options.text, options.file, options.height = value, FRIZ, options.height or 10
		return Text.Layout(options)
	end

	it("reports nothing for an empty string", function()
		assert.equals(0, text:GetStringWidth())
		assert.equals(0, text:GetUnboundedStringWidth())
		assert.equals(0, text:GetStringHeight())
		assert.equals(0, text:GetNumLines())
		assert.is_false(text:IsTruncated())
		assert.equals(10, text:GetLineHeight())
	end)

	it("keeps the fixed width for secret text", function()
		text:SetText(Mock.Secret("Thrall"))
		assert.equals(50, text:GetStringWidth())
		assert.equals(1, text:GetNumLines())
	end)

	it("estimates without a font file, and warns", function()
		Mock.fontFile = function() return nil end
		text:SetText("|cffffd200Thrall|r")
		assert.equals(6 * 10 * 0.62, text:GetStringWidth())
		assert.equals(10, text:GetStringHeight())
	end)

	it("reads its shadow from the font object until it sets its own", function()
		assert.same({ 1, -1 }, { text:GetShadowOffset() })
		assert.same({ 0, 0, 0, 1 }, { text:GetShadowColor() })
		local plain = frame:CreateFontString(nil, "ARTWORK", "GameTooltipText")
		assert.same({ 0, 0 }, { plain:GetShadowOffset() })
		text:SetShadowOffset(2, -2)
		text:SetShadowColor(1, 0, 0, 0.5)
		assert.same({ 2, -2 }, { text:GetShadowOffset() })
		assert.same({ 1, 0, 0, 0.5 }, { text:GetShadowColor() })
		assert.same({ 1, -1 }, { GameFontNormalSmall:GetShadowOffset() })
	end)

	if not FRIZ then
		io.stderr:write("wowmock text spec: Fonts\\FRIZQT__.TTF is not cached and can't be fetched; measured specs skipped\n")
		return
	end

	it("measures with the font object's real font, colour codes aside", function()
		text:SetText("Thrall")
		local plain = text:GetStringWidth()
		assert.equals(Measured("Thrall").width, plain)
		text:SetText("|cffffd200Thrall|r")
		assert.equals(plain, text:GetStringWidth())
		assert.equals(plain, text:GetUnboundedStringWidth())
		assert.equals(plain, text:GetWrappedWidth())
		assert.equals(10, text:GetStringHeight())
		assert.equals(1, text:GetNumLines())
		text:SetText(1234)
		assert.equals(Measured("1234").width, text:GetStringWidth())
	end)

	it("follows SetFont over the font object", function()
		text:SetFont([[Fonts\FRIZQT__.TTF]], 20, "")
		text:SetText("Thrall")
		assert.equals(Measured("Thrall", { height = 20 }).width, text:GetStringWidth())
		assert.equals(20, text:GetStringHeight())
		assert.equals(20, text:GetLineHeight())
	end)

	it("wraps inside its width, with spacing and a line limit", function()
		local value = "The quick brown fox jumps over the lazy dog."
		text:SetWidth(80)
		text:SetText(value)
		local expected = Measured(value, { width = 80 })
		assert.equals(expected.numLines, text:GetNumLines())
		assert.equals(expected.width, text:GetWrappedWidth())
		assert.equals(expected.width, text:GetStringWidth())
		assert.equals(Measured(value).width, text:GetUnboundedStringWidth())
		assert.equals(expected.numLines * 10, text:GetStringHeight())
		assert.is_false(text:IsTruncated())
		text:SetSpacing(2)
		assert.equals(2, text:GetSpacing())
		assert.equals(expected.numLines * 12 - 2, text:GetStringHeight())
		text:SetMaxLines(2)
		assert.equals(2, text:GetMaxLines())
		assert.equals(2, text:GetNumLines())
		assert.is_true(text:IsTruncated())
	end)

	it("truncates without word wrap, and breaks words with non-space wrap", function()
		text:SetWidth(60)
		text:SetWordWrap(false)
		assert.is_false(text:CanWordWrap())
		text:SetText("Health 12,345 / 20,000")
		assert.equals(1, text:GetNumLines())
		assert.is_true(text:IsTruncated())
		text:SetWordWrap(true)
		text:SetText("Supercalifragilisticexpialidocious")
		assert.is_true(text:IsTruncated())
		text:SetNonSpaceWrap(true)
		assert.is_true(text:CanNonSpaceWrap())
		assert.is_true(text:GetNumLines() > 1)
		assert.is_false(text:IsTruncated())
	end)

	it("measures at the effective scale's pixel size", function()
		frame:SetScale(2)
		assert.equals(2, text:GetEffectiveScale())
		text:SetText("Flash of Light")
		assert.equals(Measured("Flash of Light", { scale = 2 }).width, text:GetStringWidth())
		Mock.textScale = 1.5
		assert.equals(Measured("Flash of Light", { scale = 3 }).width, text:GetStringWidth())
	end)
end)

describe("inherited font objects", function()
	before_each(function()
		Mock.Install()
	end)

	it("report the font of the object they inherit", function()
		-- Blizzard's FontStyles.xml: GameFontNormal_NoShadow inherits the SystemFont_Med1 family.
		local file, height = GameFontNormal_NoShadow:GetFont()
		assert.same({ [[Fonts\FRIZQT__.TTF]], 12 }, { file, height })
		local base = CreateFont("SpecBaseFont")
		base:SetFont([[Fonts\ARIALN.TTF]], 15, "")
		local child = CreateFont("SpecChildFont")
		child:SetFontObject(base)
		assert.equals([[Fonts\ARIALN.TTF]], (child:GetFont()))
		local text = CreateFrame("Frame"):CreateFontString(nil, "ARTWORK")
		text:SetFontObject(child)
		file, height = text:GetFont()
		assert.same({ [[Fonts\ARIALN.TTF]], 15 }, { file, height })
		child:SetFont([[Fonts\MORPHEUS.TTF]], 11, "")
		assert.equals([[Fonts\MORPHEUS.TTF]], (text:GetFont()))
	end)
end)

describe("font strings sized to their own text", function()
	local MockState = require("wowproof.adapters.mock_state")
	local Layout = require("wowproof.layout")
	local Paint = require("wowproof.paint")
	local Quads = require("wowproof.quads")
	local resolve = GameFonts.Default()
	if not (resolve and resolve([[Fonts\MORPHEUS.TTF]]) and FRIZ) then return end

	-- The glyph quads `region` draws at `scale` device pixels per unit.
	local function Glyphs(region, scale)
		local adapter = MockState({ objects = function() return Mock.objects end, globals = _G })
		local layout = Layout.New(adapter, { width = 400, height = 300 })
		local quads = Paint.Render({
			adapter = adapter, root = region:GetParent(), layout = layout, pad = 0, scale = scale,
			context = Quads.Context, background = "#000000", fontFile = resolve,
		}).quads
		local count = 0
		for _, quad in ipairs(quads) do
			if quad.glyph then count = count + 1 end
		end
		return count
	end

	it("draw their whole text at any device scale", function()
		Mock.Install()
		Mock.textScale, Mock.fontFile = 1, nil
		local frame = CreateFrame("Frame", nil, UIParent)
		frame:SetPoint("TOPLEFT")
		frame:SetSize(300, 100)
		local cases = 0
		for _, font in ipairs({ [[Fonts\FRIZQT__.TTF]], [[Fonts\MORPHEUS.TTF]] }) do
			for _, size in ipairs({ 10, 14 }) do
				for _, value in ipairs({ "43.5, 66.0", "Elwynn Forest", "Kobold Candles 3/8" }) do
					local fit = frame:CreateFontString(nil, "ARTWORK")
					fit:SetFont(font, size, "")
					fit:SetWordWrap(false)
					fit:SetShadowOffset(1, -1)
					fit:SetPoint("TOPLEFT")
					fit:SetText(value)
					fit:SetWidth(fit:GetUnboundedStringWidth())
					for _, scale in ipairs({ 1.25, 1.875, 2 }) do
						local fitted = Glyphs(fit, scale)
						fit:SetWidth(1000)
						local free = Glyphs(fit, scale)
						fit:SetWidth(fit:GetUnboundedStringWidth())
						assert.equals(free, fitted, font .. " " .. size .. " " .. value .. " at " .. scale)
						cases = cases + 1
					end
					fit:Hide()
				end
			end
		end
		assert.equals(36, cases)
	end)
end)
