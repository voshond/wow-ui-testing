-- Records what the client's font strings report, for wow-ui-testing's text
-- measurer specs (spec/fixtures/text/). It runs once, 3 seconds after login
-- or /reload, and writes WutTextMetricsDB. /reload again to save it to disk.

local FONTS = {
	[[Fonts\FRIZQT__.TTF]],
	[[Fonts\ARIALN.TTF]],
	[[Fonts\skurri.ttf]],
	[[Fonts\MORPHEUS.TTF]],
}

local SIZES = { 9, 10, 12, 14, 24 }

local FLAGS = { "", "OUTLINE", "THICKOUTLINE" }

local STRINGS = {
	"",
	" ",
	"Hello World",
	"Thrall",
	"Flash of Light",
	"AVAWAY To Ty Yo",
	"iiiiiiiiii",
	"WWWWWWWWWW",
	"0123456789",
	"12:34",
	"99.9%",
	"Health: 12,345 / 20,000",
	"The quick brown fox jumps over the lazy dog.",
	"  two leading and trailing  ",
	"|cffff0000Red|r and |cff00ff00green|r",
	"Gold |TInterface\\MoneyFrame\\UI-GoldIcon:0|t coin",
	"Icon |TInterface\\Icons\\INV_Misc_QuestionMark:16:16|t sized",
	"Atlas |A:classicon-mage:0:0|a text",
	"Line one|nLine two",
	"Ärger über Öl",
}

-- Strings laid out in a box: width, height (0 = unbounded), word wrap, non-space wrap, max lines.
local BOXES = {
	{ text = "The quick brown fox jumps over the lazy dog.", width = 80 },
	{ text = "The quick brown fox jumps over the lazy dog.", width = 80, maxLines = 2 },
	{ text = "The quick brown fox jumps over the lazy dog.", width = 80, height = 20 },
	{ text = "The quick brown fox jumps over the lazy dog.", width = 80, wordWrap = false },
	{ text = "Supercalifragilisticexpialidocious", width = 60 },
	{ text = "Supercalifragilisticexpialidocious", width = 60, nonSpaceWrap = true },
	{ text = "Health: 12,345 / 20,000", width = 200 },
	{ text = "Line one|nLine two", width = 200 },
	{ text = "Line one|nLine two", width = 200, spacing = 4 },
}

local function Try(object, method, ...)
	if not object[method] then return nil end
	local ok, a, b = pcall(object[method], object, ...)
	if ok then return a, b end
	return nil
end

local function Measure(fs, text)
	fs:SetText(text)
	return {
		text = text,
		width = Try(fs, "GetStringWidth"),
		unbounded = Try(fs, "GetUnboundedStringWidth"),
		height = Try(fs, "GetStringHeight"),
		lineHeight = Try(fs, "GetLineHeight"),
		lines = Try(fs, "GetNumLines"),
		wrapped = Try(fs, "GetWrappedWidth"),
		truncated = Try(fs, "IsTruncated"),
	}
end

local function Holder(pixelScale)
	local _, screenHeight = GetPhysicalScreenSize()
	local holder = CreateFrame("Frame", nil, pixelScale and nil or UIParent)
	if pixelScale then holder:SetScale(pixelScale * 768 / screenHeight) end
	holder:SetSize(10, 10)
	holder:SetPoint("CENTER")
	return holder
end

local function Record()
	local screenWidth, screenHeight = GetPhysicalScreenSize()
	local version, build = GetBuildInfo()
	local db = {
		version = version,
		build = build,
		screen = { screenWidth, screenHeight },
		uiParentScale = UIParent:GetEffectiveScale(),
		uiScale = GetCVar("uiScale"),
		useUiScale = GetCVar("useUiScale"),
		scales = {},
	}
	for _, pixelScale in ipairs({ 1, 2, false }) do
		local holder = Holder(pixelScale or nil)
		local fs = holder:CreateFontString(nil, "ARTWORK")
		local key = pixelScale and tostring(pixelScale) or "native"
		local set = {
			pixelScale = pixelScale or holder:GetEffectiveScale() * screenHeight / 768,
			effectiveScale = holder:GetEffectiveScale(),
			fonts = {},
		}
		db.scales[key] = set
		for _, font in ipairs(FONTS) do
			local byFont = {}
			set.fonts[font] = byFont
			for _, size in ipairs(SIZES) do
				for _, flags in ipairs(FLAGS) do
					if fs:SetFont(font, size, flags) then
						fs:SetWidth(0)
						fs:SetHeight(0)
						local entry = { size = size, flags = flags, font = { fs:GetFont() }, strings = {}, boxes = {} }
						byFont[#byFont + 1] = entry
						for _, text in ipairs(STRINGS) do entry.strings[#entry.strings + 1] = Measure(fs, text) end
						if flags == "" then
							for _, box in ipairs(BOXES) do
								fs:SetWidth(box.width)
								fs:SetHeight(box.height or 0)
								fs:SetWordWrap(box.wordWrap ~= false)
								fs:SetNonSpaceWrap(box.nonSpaceWrap == true)
								fs:SetMaxLines(box.maxLines or 0)
								fs:SetSpacing(box.spacing or 0)
								local measured = Measure(fs, box.text)
								for field, value in pairs(box) do measured["box_" .. field] = value end
								entry.boxes[#entry.boxes + 1] = measured
							end
							fs:SetWidth(0)
							fs:SetHeight(0)
							fs:SetWordWrap(true)
							fs:SetNonSpaceWrap(false)
							fs:SetMaxLines(0)
							fs:SetSpacing(0)
						end
					end
				end
			end
		end
		holder:Hide()
	end
	WutTextMetricsDB = db
	print("|cff33ff99WutTextMetrics|r: recorded. Type /reload to save it, then remove the addon.")
end

local frame = CreateFrame("Frame")
frame:RegisterEvent("PLAYER_LOGIN")
frame:SetScript("OnEvent", function()
	C_Timer.After(3, Record)
end)
