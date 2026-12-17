local Text = require("wowproof.text")
local Markup = require("wowproof.markup")
local GameFonts = require("wowproof.sources.game_fonts")

local fonts = GameFonts.Default()
local FRIZ = fonts and fonts([[Fonts\FRIZQT__.TTF]])

describe("wowproof text", function()
	it("maps game font paths to the client's file IDs, case and slashes aside", function()
		assert.equals("frizqt__.ttf", GameFonts.FontName([[Fonts\FRIZQT__.TTF]]))
		assert.equals("arialn.ttf", GameFonts.FontName("fonts/ARIALN.ttf"))
		assert.is_nil(GameFonts.FontName([[Interface\AddOns\Own\Font.ttf]]))
		assert.is_nil(GameFonts.FontName([[Fonts\NotAFont.ttf]]))
		assert.is_not_nil(GameFonts.PinnedBuild():match("^%d+%.%d+%.%d+%.%d+$"))
	end)

	it("serves cached fonts without fetching", function()
		local dir = os.tmpname()
		os.remove(dir)
		os.execute("mkdir -p " .. dir .. "/fonts-1.2.3.4 && printf ttf > " .. dir .. "/fonts-1.2.3.4/skurri.ttf")
		local source = GameFonts.New({ build = "1.2.3.4", dir = dir, fetch = false })
		assert.equals(dir .. "/fonts-1.2.3.4/skurri.ttf", source([[Fonts\SKURRI.TTF]]))
		assert.is_nil(source([[Fonts\MORPHEUS.TTF]]))
		os.execute("rm -rf " .. dir)
	end)

	it("reads ||, the |4 plural, |cn named colours, |H links and |K strings", function()
		local white, red = { 1, 1, 1, 1 }, { 1, 0, 0, 1 }
		assert.same({ { "a|n b\nc", white } }, Markup.Segments("a||n b|nc", white))
		assert.same({ { "1 item, 3 items", white } }, Markup.Segments("1 |4item:items;, 3 |4item:items;", white))
		local named = Markup.Segments("|cnRED_FONT_COLOR:Low|r ok", white, function(name)
			return name == "RED_FONT_COLOR" and red or nil
		end)
		assert.same({ { "Low", red }, { " ok", white } }, named)
		assert.same({ { "Low", white } }, Markup.Segments("|cnRED_FONT_COLOR:Low|r", white))
		assert.same({ { "[Sword] by q12", white } }, Markup.Segments("|Hitem:123|h[Sword]|h by |Kq12|k", white))
	end)

	if not FRIZ then
		io.stderr:write("wowproof text spec: Fonts\\FRIZQT__.TTF is not cached and can't be fetched; layout specs skipped\n")
		return
	end

	local function Layout(text, options)
		options = options or {}
		options.text, options.file, options.height = text, FRIZ, options.height or 12
		return Text.Layout(options)
	end

	it("measures with the font's advances, and caches one layout per input", function()
		local wide, narrow = Layout("WWWWWWWWWW"), Layout("iiiiiiiiii")
		assert.is_true(wide.width > 2 * narrow.width)
		assert.equals(Layout("WWWWWWWWWW"), wide)
		assert.equals(wide.width, wide.unbounded)
		assert.equals(1, wide.numLines)
		assert.equals(12, wide.height)
		assert.is_false(wide.truncated)
	end)

	it("doesn't count colour codes, and measures inline icons at the font height", function()
		local plain = Layout("Thrall").width
		assert.equals(plain, Layout("|cffff0000Thrall|r").width)
		assert.equals(plain, Layout("|cffff0000Thr|r|cff00ff00all|r").width)
		local icon = Layout("Thrall|TInterface\\Icons\\Spell:0|t").width
		assert.equals(plain + 12, icon)
		assert.equals(plain + 20, Layout("Thrall|TInterface\\Icons\\Spell:20|t").width)
		assert.equals(plain + 12, Layout("Thrall|A:classicon-mage:0:0|a").width)
		assert.equals(plain + 30, Layout("Thrall|A:classicon-mage:10:30|a").width)
	end)

	it("measures device pixels, so the width follows the scale only by hinting", function()
		local one, two = Layout("Flash of Light"), Layout("Flash of Light", { scale = 2 })
		assert.is_true(math.abs(one.width - two.width) <= 2)
		assert.equals(one.height, two.height)
		assert.equals(2, two.sized.pixels / one.sized.pixels)
	end)

	it("starts a line at |n and measures the widest", function()
		local layout = Layout("Short|nA much longer line")
		assert.equals(2, layout.numLines)
		assert.equals(24, layout.height)
		assert.equals(Layout("A much longer line").width, layout.width)
		assert.equals(layout.width, layout.unbounded)
		assert.equals(32, Layout("Short|nA much longer line", { spacing = 8 }).height)
	end)

	it("wraps at spaces inside the width, dropping the spaces at the break", function()
		local text = "The quick brown fox jumps over the lazy dog."
		local layout = Layout(text, { width = 80 })
		assert.is_true(layout.numLines > 1)
		assert.is_false(layout.truncated)
		for _, line in ipairs(layout.lines) do
			assert.is_true(line.width <= 80)
			assert.is_true(line.items[1].item.code ~= 32)
			assert.is_true(line.items[#line.items].item.code ~= 32)
		end
		assert.equals(Layout(text).width, layout.unbounded)
		assert.equals(layout.numLines * 12, layout.height)
		assert.equals(layout.numLines * 12 + (layout.numLines - 1) * 3, Layout(text, { width = 80, spacing = 3 }).height)
	end)

	it("stops at SetMaxLines and the region height, and is then truncated", function()
		local text = "The quick brown fox jumps over the lazy dog."
		local lines = Layout(text, { width = 80, maxLines = 2 })
		assert.equals(2, lines.numLines)
		assert.is_true(lines.truncated)
		local box = Layout(text, { width = 80, maxHeight = 30 })
		assert.equals(2, box.numLines)
		assert.is_true(box.truncated)
		assert.equals(1, Layout(text, { width = 80, maxHeight = 5 }).numLines)
	end)

	it("keeps one line without word wrap and is truncated past the width", function()
		local layout = Layout("The quick brown fox jumps over the lazy dog.", { width = 80, wordWrap = false })
		assert.equals(1, layout.numLines)
		assert.is_true(layout.truncated)
		assert.is_true(layout.unbounded > 80)
		assert.is_false(Layout("Fox", { width = 80, wordWrap = false }).truncated)
	end)

	it("breaks a long word only with SetNonSpaceWrap", function()
		local word = "Supercalifragilisticexpialidocious"
		local runOn = Layout(word, { width = 60 })
		assert.equals(1, runOn.numLines)
		assert.is_true(runOn.truncated)
		local broken = Layout(word, { width = 60, nonSpaceWrap = true })
		assert.is_true(broken.numLines > 1)
		assert.is_false(broken.truncated)
		for _, line in ipairs(broken.lines) do assert.is_true(line.width <= 60) end
	end)

	local function Plain(line)
		local codes = {}
		for _, placed in ipairs(line.items) do codes[#codes + 1] = string.char(placed.item.code or 63) end
		return table.concat(codes)
	end

	it("ends the last line in ... when the line limit cuts the text", function()
		local layout = Layout("The quick brown fox jumps over the lazy dog.", { width = 80, maxLines = 2 })
		local last = layout.lines[2]
		assert.is_true(Plain(last):sub(-3) == "...", Plain(last))
		assert.is_true(last.width <= 80)
		assert.is_false(Plain(layout.lines[1]):find("...", 1, true) ~= nil)
		assert.equals("Fox...", Plain(Layout("Fox|nHound", { maxLines = 1 }).lines[1]))
	end)

	it("cuts a line wider than its width to fit the ..., keeping the measured width", function()
		local text = "The quick brown fox jumps over the lazy dog."
		local layout = Layout(text, { width = 80, wordWrap = false })
		local line = layout.lines[1]
		assert.equals("...", Plain(line):sub(-3))
		assert.is_true(line.width <= 80)
		assert.is_true(line.width > 60)
		assert.equals(Layout(text).width, layout.width)
		local word = Layout("Supercalifragilisticexpialidocious", { width = 60 }).lines[1]
		assert.equals("...", Plain(word):sub(-3))
		assert.is_true(word.width <= 60)
	end)

	it("colours the ... like the text before it", function()
		local layout = Layout("|cffff0000The quick brown fox jumps over the lazy dog.", { width = 80, wordWrap = false })
		local items = layout.lines[1].items
		assert.same({ 1, 0, 0, 1 }, items[#items].item.color)
	end)

	it("doesn't wrap a region sized to its own text", function()
		local width = Layout("Flash of Light", { scale = 2 }).width
		assert.equals(1, Layout("Flash of Light", { scale = 2, width = width * 3 / 3 }).numLines)
	end)
end)
