-- The one text measurer: lays out a font string's text with the real font's
-- advances and kerning (wowproof.glyphs), and feeds wowmock's string getters
-- and the quad backend's drawing from the same layout. LuaJIT only (ffi).
local Glyphs = require("wowproof.glyphs")
local Markup = require("wowproof.markup")

local Text = {}

local SPACE = 32
local ELLIPSIS = "..."
local MAX_CACHE = 4096
-- Device pixels a line may pass its bound by: a region sized to its own text
-- comes back through the scale with rounding noise and must not wrap.
local SLACK = 0.01

-- Like the client: an inline icon with no size takes the font height, and
-- a width of 0 takes the height.
local function DefaultIconSize(icon, height)
	local iconHeight = icon.height or height
	return icon.width or iconHeight, iconHeight
end

-- Each hard line (split at |n) as a list of items: glyphs { code, glyph,
-- color } and icons { icon, width, height }. Advances and kerning are in
-- device pixels; `kern` is the kerning against the item before.
local function Items(o, sized)
	local lines, current, previous = {}, {}, nil
	lines[1] = current
	for _, segment in ipairs(Markup.Segments(o.text, o.color, o.namedColor)) do
		if segment.icon then
			local width, height = (o.iconSize or DefaultIconSize)(segment.icon, o.height)
			current[#current + 1] = {
				icon = segment.icon, width = width, height = height,
				advance = (width + math.max(segment.icon.x, 0)) * o.scale, kern = 0,
			}
			previous = nil
		else
			for _, code in ipairs(Glyphs.Codes(segment[1])) do
				if code == 10 then
					current, previous = {}, nil
					lines[#lines + 1] = current
				else
					local glyph = Glyphs.Glyph(sized, code)
					current[#current + 1] = {
						code = code, glyph = glyph, color = segment[2],
						advance = glyph.advance, kern = Glyphs.Kerning(sized, previous, glyph.index),
					}
					previous = glyph.index
				end
			end
		end
	end
	return lines
end

-- Width in device pixels of items first..last.
local function SpanWidth(items, first, last)
	local width = 0
	for index = first, last do
		width = width + items[index].advance + (index > first and items[index].kern or 0)
	end
	return width
end

local function IsSpace(item)
	return item and item.code == SPACE
end

-- One laid-out line: its items with x (device pixels from the line start).
local function Line(items, first, last)
	local line, pen = { items = {} }, 0
	for index = first, last do
		local item = items[index]
		if index > first then pen = pen + item.kern end
		line.items[#line.items + 1] = { item = item, x = pen }
		pen = pen + item.advance
	end
	line.pixels = pen
	return line
end

-- Greedy wrap of one hard line at spaces, or anywhere with nonSpaceWrap.
-- Returns the lines and whether a word stays wider than the bound.
local function Wrap(items, bound, nonSpaceWrap)
	local lines, overflow = {}, false
	local first = 1
	while first <= #items do
		local last, lastSpace = first, nil
		while last < #items do
			if IsSpace(items[last + 1]) then lastSpace = last + 1 end
			if SpanWidth(items, first, last + 1) > bound + SLACK then break end
			last = last + 1
		end
		local next
		if last < #items then
			if lastSpace and lastSpace > first then
				last, next = lastSpace - 1, lastSpace + 1
			elseif nonSpaceWrap then
				next = last + 1
			else
				-- No break inside the bound: the word runs on to the next space.
				local stop = last + 1
				while stop <= #items and not IsSpace(items[stop]) do stop = stop + 1 end
				last, next = stop - 1, stop + 1
			end
		else
			next = last + 1
		end
		while last > first and IsSpace(items[last]) do last = last - 1 end
		local line = Line(items, first, last)
		if line.pixels > bound + SLACK then overflow = true end
		lines[#lines + 1] = line
		first = next
		while first <= #items and IsSpace(items[first]) do first = first + 1 end
	end
	if #lines == 0 then lines[1] = Line(items, 1, 0) end
	return lines, overflow
end

-- The line cut to fit "..." inside the bound (no bound: appended), like
-- the client's last visible line and a line too wide for its region.
local function Ellipsize(line, bound, sized, color)
	local items = {}
	for index, placed in ipairs(line.items) do items[index] = placed.item end
	local dots, previous = {}, nil
	for _, code in ipairs(Glyphs.Codes(ELLIPSIS)) do
		local glyph = Glyphs.Glyph(sized, code)
		dots[#dots + 1] = { code = code, glyph = glyph, advance = glyph.advance, kern = Glyphs.Kerning(sized, previous, glyph.index) }
		previous = glyph.index
	end
	local dotsWidth = SpanWidth(dots, 1, #dots)
	local keep = #items
	local function Fits()
		return not bound or keep == 0 or SpanWidth(items, 1, keep) + dotsWidth <= bound + SLACK
	end
	while keep > 0 and (IsSpace(items[keep]) or not Fits()) do keep = keep - 1 end
	local last = items[keep]
	for index, dot in ipairs(dots) do
		dot.color = last and last.color or color
		if index == 1 then
			dot.kern = last and last.glyph and Glyphs.Kerning(sized, last.glyph.index, dot.glyph.index) or 0
		end
		items[keep + index] = dot
	end
	return Line(items, 1, keep + #dots)
end

local function Key(o)
	local color = o.color or {}
	return table.concat({
		color[1] or "", color[2] or "", color[3] or "", color[4] or "",
		o.file, o.height, o.scale, o.width or 0, o.maxHeight or 0, tostring(o.wordWrap ~= false),
		tostring(o.nonSpaceWrap == true), o.maxLines or 0, o.spacing or 0, tostring(o.namedColor), o.text,
	}, "\1")
end

local cache, cached = {}, 0

-- options: text, file (.ttf path), height (font height in UI units), scale
-- (device pixels per UI unit, default 1), width and maxHeight (bounds, 0 =
-- none), wordWrap (default true), nonSpaceWrap, maxLines (0 = none), spacing,
-- color (base colour of the runs), namedColor(name) -> colour for |cn codes
-- and iconSize(icon, height) -> width, height. A cut last line and a line
-- wider than the width end in "...".
-- Returns nil when the font file does not load. Sizes are in UI units:
-- { lines = { { items = { { item, x } }, width } }, width, unbounded, height,
--   lineHeight, ascent, numLines, truncated, sized, scale }
function Text.Layout(options)
	local o = {}
	for key, value in pairs(options) do o[key] = value end
	o.text, o.scale, o.spacing = tostring(o.text or ""), o.scale or 1, o.spacing or 0
	if not o.file or not o.height or o.height <= 0 then return nil end
	-- A host's icon sizes can change between calls; only text without icons caches then.
	local key = (not o.iconSize or not o.text:find("|[TA]")) and Key(o)
	if key and cache[key] then return cache[key] end
	local sized = Glyphs.Sized(o.file, o.height * o.scale)
	if not sized then return nil end

	local scale = o.scale
	local bound = (o.width or 0) > 0 and o.width * scale or nil
	local wrap = o.wordWrap ~= false
	local lines, unbounded, truncated = {}, 0, false
	for _, items in ipairs(Items(o, sized)) do
		local whole = SpanWidth(items, 1, #items)
		unbounded = math.max(unbounded, whole)
		if bound and wrap then
			local wrapped, overflow = Wrap(items, bound, o.nonSpaceWrap)
			truncated = truncated or overflow
			for _, line in ipairs(wrapped) do lines[#lines + 1] = line end
		else
			if bound and whole > bound + SLACK then truncated = true end
			lines[#lines + 1] = Line(items, 1, #items)
		end
	end

	local lineHeight = o.height
	local limit = (o.maxLines or 0) > 0 and o.maxLines or math.huge
	if (o.maxHeight or 0) > 0 then
		limit = math.min(limit, math.max(1, math.floor((o.maxHeight + o.spacing) / (lineHeight + o.spacing) + 1e-6)))
	end
	local cut = #lines > limit
	if cut then
		truncated = true
		for index = #lines, limit + 1, -1 do lines[index] = nil end
	end

	-- The measured width is the text's; the "..." only changes what draws.
	local widest = 0
	for index, line in ipairs(lines) do
		widest = math.max(widest, line.pixels / scale)
		if (cut and index == #lines) or (bound and line.pixels > bound + SLACK) then
			lines[index] = Ellipsize(line, bound, sized, o.color)
		end
		lines[index].width = lines[index].pixels / scale
	end
	local layout = {
		lines = lines,
		width = widest,
		unbounded = unbounded / scale,
		lineHeight = lineHeight,
		ascent = lineHeight * sized.ascender / (sized.ascender - sized.descender),
		spacing = o.spacing,
		numLines = #lines,
		height = #lines * lineHeight + (#lines - 1) * o.spacing,
		truncated = truncated,
		sized = sized,
		scale = scale,
	}
	if key then
		if cached >= MAX_CACHE then cache, cached = {}, 0 end
		cache[key], cached = layout, cached + 1
	end
	return layout
end

return Text
