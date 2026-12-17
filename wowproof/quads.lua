-- Paint backend that emits a flat quad list instead of SVG markup, like the
-- client's own batcher: 4 positions, 4 texture coordinates, 4 corner colours,
-- a blend mode, a clip rect and an image (a PNG path or a glyph bitmap).
-- Corners are in the client's SetTexCoord order: upper left, lower left,
-- upper right, lower right. Positions are UI units; wowproof.rasterize paints it.
local Paint = require("wowproof.paint")
local Glyphs = require("wowproof.glyphs")

local Multiply, Clamp, Intersect = Paint.Multiply, Paint.Clamp, Paint.Intersect

local Quads = {}

local Context = setmetatable({}, { __index = Paint.Context })
Context.__index = Context
Quads.Context = Context

local WHITE = { 1, 1, 1, 1 }
local BLACK = { 0, 0, 0, 1 }
local OUTLINE_COLOR = { 1, 0, 1, 0.6 }
local FULL_UV = { 0, 0, 0, 1, 1, 0, 1, 1 }

local function Corners(rect)
	local left, top = rect.left, rect.top
	local right, bottom = left + rect.width, top + rect.height
	return { left, top, left, bottom, right, top, right, bottom }
end

local function Scaled(color, alpha)
	return { color[1] or 1, color[2] or 1, color[3] or 1, Clamp((color[4] or 1) * alpha) }
end

function Context:Quads()
	self.quads = self.quads or {}
	self.groups = self.groups or {}
	self.clipStack = self.clipStack or {}
	return self.quads
end

function Context:Add(quad)
	local quads = self:Quads()
	quad.clip = self.clipStack[#self.clipStack]
	local group = self.groups[#self.groups]
	if group then
		quad.blend = quad.blend or group.blend
		quad.desaturation = group.desaturation
	end
	quads[#quads + 1] = quad
end

function Context:Emit()
	error("wowproof: the quad backend has no markup", 2)
end

function Context:ImageDef(key, load)
	local cached = self.images[key]
	if cached ~= nil then return cached or nil end
	local png, width, height, rect = load()
	if not png then
		self.images[key] = false
		return nil
	end
	local image = { id = png, width = width, height = height, rect = rect }
	self.images[key] = image
	return image
end

function Context:FillRect(rect, color, alpha, blend)
	local corner = Scaled(color, alpha)
	self:Add({ pos = Corners(rect), uv = FULL_UV, colors = { corner, corner, corner, corner }, blend = blend })
end

function Context:FillGradient(rect, from, to, vertical, alpha, blend)
	from, to = Scaled(from, alpha), Scaled(to, alpha)
	-- Like SetGradient: horizontal runs left to right, vertical bottom to top.
	local colors = vertical and { to, from, to, from } or { from, from, to, to }
	self:Add({ pos = Corners(rect), uv = FULL_UV, colors = colors, blend = blend })
end

function Context:BeginGroup(group)
	self:Quads()
	self.groups[#self.groups + 1] = group
end

function Context:EndGroup()
	self.groups[#self.groups] = nil
end

function Context:PushClip(clip)
	self:Quads()
	local outer = self.clipStack[#self.clipStack]
	self.clipStack[#self.clipStack + 1] = outer and (Intersect(outer, clip) or { left = 0, top = 0, width = 0, height = 0 }) or clip
end

function Context:PopClip()
	self.clipStack[#self.clipStack] = nil
end

function Context:GroupColor()
	local group = self.groups[#self.groups] or {}
	return Scaled(Multiply(WHITE, group.tint), group.alpha or 1)
end

function Context:DrawImagePiece(image, target, source)
	if target.width <= 0 or target.height <= 0 or source.width <= 0 or source.height <= 0 then return end
	local width, height = image.width or 1, image.height or 1
	local left, right = source.left / width, (source.left + source.width) / width
	local top, bottom = source.top / height, (source.top + source.height) / height
	local color = self:GroupColor()
	self:Add({
		pos = Corners(target),
		uv = { left, top, left, bottom, right, top, right, bottom },
		colors = { color, color, color, color },
		image = image.id,
	})
end

function Context:DrawImageAffine(image, rect, coords)
	if rect.width <= 0 or rect.height <= 0 then return end
	local uv = coords
	if #coords < 8 then
		local left, right, top, bottom = coords[1], coords[2], coords[3], coords[4]
		uv = { left, top, left, bottom, right, top, right, bottom }
	end
	local color = self:GroupColor()
	self:Add({ pos = Corners(rect), uv = uv, colors = { color, color, color, color }, image = image.id, wrap = true })
end

local function Edges(rect, thickness)
	return {
		{ left = rect.left, top = rect.top, width = rect.width, height = thickness },
		{ left = rect.left, top = rect.top + rect.height - thickness, width = rect.width, height = thickness },
		{ left = rect.left, top = rect.top, width = thickness, height = rect.height },
		{ left = rect.left + rect.width - thickness, top = rect.top, width = thickness, height = rect.height },
	}
end

function Context:DrawPlaceholder(rect, alpha)
	local color = Paint.PLACEHOLDER_COLOR
	self:FillRect(rect, color, alpha)
	for _, edge in ipairs(Edges(rect, 0.5)) do self:FillRect(edge, { color[1], color[2], color[3], 0.5 }, alpha) end
end

function Context:DrawOutline(_, rect)
	for _, edge in ipairs(Edges(rect, 0.5)) do self:FillRect(edge, OUTLINE_COLOR, 1) end
end

-- Text

local function Lines(segments)
	local lines, current = {}, {}
	lines[1] = current
	for _, segment in ipairs(segments) do
		if segment.icon then
			current[#current + 1] = segment
		else
			local text, color = segment[1], segment[2]
			local start = 1
			while true do
				local stop = text:find("\n", start, true)
				local piece = text:sub(start, (stop or #text + 1) - 1)
				if piece ~= "" then current[#current + 1] = { piece, color } end
				if not stop then break end
				current = {}
				lines[#lines + 1] = current
				start = stop + 1
			end
		end
	end
	return lines
end

-- Grows a glyph's coverage by radius pixels, for OUTLINE and THICKOUTLINE.
local function Dilate(glyph, radius)
	local key = "outline" .. radius
	if glyph[key] then return glyph[key] end
	local ffi = require("ffi")
	local width, height = glyph.width + radius * 2, glyph.height + radius * 2
	local alpha = ffi.new("uint8_t[?]", math.max(width * height, 1))
	for y = 0, height - 1 do
		for x = 0, width - 1 do
			local best = 0
			for dy = -radius, radius do
				local sy = y - radius + dy
				if sy >= 0 and sy < glyph.height then
					for dx = -radius, radius do
						local sx = x - radius + dx
						if sx >= 0 and sx < glyph.width and dx * dx + dy * dy <= radius * radius + radius then
							local value = glyph.alpha[sy * glyph.width + sx]
							if value > best then best = value end
						end
					end
				end
			end
			alpha[y * width + x] = best
		end
	end
	local outline = { width = width, height = height, alpha = alpha, left = glyph.left - radius, top = glyph.top + radius }
	glyph[key] = outline
	return outline
end

function Context:GlyphQuad(bitmap, penX, baseline, color, alpha)
	if bitmap.width == 0 or bitmap.height == 0 then return end
	local scale = self.scale
	local corner = Scaled(color, alpha)
	self:Add({
		pos = Corners({
			left = penX + bitmap.left / scale,
			top = baseline - bitmap.top / scale,
			width = bitmap.width / scale,
			height = bitmap.height / scale,
		}),
		uv = FULL_UV,
		colors = { corner, corner, corner, corner },
		image = bitmap,
		glyph = true,
	})
end

function Context:LineWidth(sized, line, size)
	local width = 0
	for _, piece in ipairs(line) do
		if piece.icon then
			local iconWidth = self:IconSize(piece.icon, size)
			piece.width = iconWidth
			width = width + iconWidth + math.max(piece.icon.x, 0)
		else
			piece.width = Glyphs.Width(sized, piece[1]) / self.scale
			width = width + piece.width
		end
	end
	return width
end

function Context:DrawRun(sized, text, penX, baseline, color, alpha, outline)
	local scale, previous = self.scale, nil
	local pen = penX * scale
	for _, code in ipairs(Glyphs.Codes(text)) do
		local glyph = Glyphs.Glyph(sized, code)
		pen = pen + Glyphs.Kerning(sized, previous, glyph.index)
		local bitmap = outline and Dilate(glyph, outline) or glyph
		self:GlyphQuad(bitmap, math.floor(pen + 0.5) / scale, baseline, outline and BLACK or color, alpha)
		pen = pen + glyph.advance
		previous = glyph.index
	end
end

function Context:DrawText(region, rect, alpha)
	local text = self.adapter.Text(region)
	if not text or text.text == nil or tostring(text.text) == "" then return end
	local size = text.size or 12
	local path = self.fontFile(text.font)
	local sized = path and Glyphs.Sized(path, size * self.scale)
	if not sized then
		self:DrawPlaceholder(rect, alpha)
		return
	end
	local scale = self.scale
	local flags = text.flags or ""
	local outline = flags:find("OUTLINE", 1, true)
		and math.max(1, math.floor(scale * (flags:find("THICK", 1, true) and 1.2 or 0.6) + 0.5)) or nil
	local lines = Lines(Paint.Segments(tostring(text.text), text.color or Paint.DEFAULT_TEXT_COLOR))
	local lineHeight = (sized.ascender - sized.descender) / scale
	local block = lineHeight * #lines
	local top = rect.top + (rect.height - block) / 2
	if text.justifyV == "TOP" then top = rect.top elseif text.justifyV == "BOTTOM" then top = rect.top + rect.height - block end
	local justify = text.justifyH or "CENTER"
	for index, line in ipairs(lines) do
		local lineTop = top + (index - 1) * lineHeight
		local baseline = math.floor((lineTop + sized.ascender / scale) * scale + 0.5) / scale
		local width = self:LineWidth(sized, line, size)
		local left = rect.left
		if justify == "CENTER" then left = rect.left + (rect.width - width) / 2 elseif justify == "RIGHT" then left = rect.left + rect.width - width end
		for pass = outline and 1 or 2, 2 do
			local cursor = left
			for _, piece in ipairs(line) do
				if piece.icon then
					if pass == 2 then
						local iconWidth, iconHeight = self:IconSize(piece.icon, size)
						local middle = lineTop + lineHeight / 2
						self:PaintTexture(piece.icon.texture, {
							left = cursor + piece.icon.x, top = middle - iconHeight / 2 - piece.icon.y,
							width = iconWidth, height = iconHeight,
						}, alpha)
					end
					cursor = cursor + piece.width + math.max(piece.icon.x, 0)
				else
					self:DrawRun(sized, piece[1], cursor, baseline, piece[2], alpha, pass == 1 and outline or nil)
					cursor = cursor + piece.width
				end
			end
		end
	end
end

function Context:Finish(view, width, height, background)
	return { view = view, width = width, height = height, background = background, quads = self:Quads() }
end

-- A readable dump of the quad list, one quad per line.
function Quads.Dump(scene)
	local out = { string.format("view %s %s %s %s background %s", scene.view.left, scene.view.top, scene.width, scene.height, scene.background) }
	local function List(values)
		local parts = {}
		for index, value in ipairs(values) do parts[index] = Paint.Number(value) end
		return table.concat(parts, ",")
	end
	for _, quad in ipairs(scene.quads) do
		local colors = {}
		for index, color in ipairs(quad.colors) do colors[index] = List(color) end
		local image = type(quad.image) == "table" and "glyph" or quad.image or "-"
		out[#out + 1] = string.format("pos=%s uv=%s colors=%s blend=%s image=%s%s", List(quad.pos), List(quad.uv),
			table.concat(colors, "/"), quad.blend or "BLEND", image:match("[^/]+$") or image,
			quad.clip and (" clip=" .. List({ quad.clip.left, quad.clip.top, quad.clip.width, quad.clip.height })) or "")
	end
	return table.concat(out, "\n") .. "\n"
end

return Quads
