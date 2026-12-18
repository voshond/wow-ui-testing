-- The paint context's drawing primitives: a flat quad list, like the
-- client's own batcher: 4 positions, 4 texture coordinates, 4 corner colours,
-- a blend mode, a clip rect and an image (a PNG path or a glyph bitmap).
-- Corners are in the client's SetTexCoord order: upper left, lower left,
-- upper right, lower right; a triangle has 3 corners and colours. Positions
-- are UI units; wowproof.rasterize paints it.
local Paint = require("wowproof.paint")
local Text = require("wowproof.text")

local Multiply, Clamp, Intersect, Edges = Paint.Multiply, Paint.Clamp, Paint.Intersect, Paint.Edges
local GradientCorners = Paint.GradientCorners

local Quads = {}

local Context = setmetatable({}, { __index = Paint.Context })
Context.__index = Context
Quads.Context = Context

local WHITE = { 1, 1, 1, 1 }
local BLACK = { 0, 0, 0, 1 }
local FULL_UV = { 0, 0, 0, 1, 1, 0, 1, 1 }

local function Corners(rect)
	local left, top = rect.left, rect.top
	local right, bottom = left + rect.width, top + rect.height
	return { left, top, left, bottom, right, top, right, bottom }
end

-- SetTexCoord's 4 or 8 values (nil for all of it) as the 8 corner values.
local function CornerUV(coords)
	if not coords or #coords < 4 then return FULL_UV end
	if #coords >= 8 then return coords end
	local left, right, top, bottom = coords[1], coords[2], coords[3], coords[4]
	return { left, top, left, bottom, right, top, right, bottom }
end

local function Scaled(color, alpha)
	return { color[1] or 1, color[2] or 1, color[3] or 1, Clamp((color[4] or 1) * alpha) }
end

function Context:Quads()
	self.quads = self.quads or {}
	self.groups = self.groups or {}
	self.clipStack = self.clipStack or {}
	self.maskStack = self.maskStack or {}
	return self.quads
end

function Context:Add(quad)
	local quads = self:Quads()
	quad.clip = self.clipStack[#self.clipStack]
	quad.masks = self.maskStack[#self.maskStack]
	local group = self.groups[#self.groups]
	if group then
		quad.blend = quad.blend or group.blend
		quad.desaturation = group.desaturation
	end
	quads[#quads + 1] = quad
end

function Context:ImageDef(key, load)
	local cached = self.images[key]
	if cached ~= nil then return cached or nil end
	local png, width, height, rect, tiles = load()
	if not png then
		self.images[key] = false
		return nil
	end
	local image = { id = png, width = width, height = height, rect = rect, tiles = tiles }
	self.images[key] = image
	return image
end

function Context:FillRect(rect, color, alpha, blend)
	local corner = Scaled(color, alpha)
	self:Add({ pos = Corners(rect), uv = FULL_UV, colors = { corner, corner, corner, corner }, blend = blend })
end

function Context:FillGradient(rect, from, to, vertical, alpha, blend)
	self:Add({ pos = Corners(rect), uv = FULL_UV, colors = GradientCorners(Scaled(from, alpha), Scaled(to, alpha), vertical), blend = blend })
end

function Context:FillQuad(corners, colors, alpha, blend)
	local scaled = {}
	for index = 1, 4 do scaled[index] = Scaled(colors[index] or colors[1], alpha) end
	self:Add({ pos = corners, uv = FULL_UV, colors = scaled, blend = blend })
end

-- A filled circle sector as a fan of triangles (cooldown swipes): centre
-- { x, y } and radius in UI units, angles in radians clockwise from 12
-- o'clock. An image (a PNG path) multiplies the colour; its texture
-- coordinates span uvRect (UI units), the circle's bounding square when nil.
-- Edges between the triangles are hard, so the fan shows no seams.
function Context:FillWedge(center, radius, from, to, color, alpha, blend, image, uvRect)
	if radius <= 0 or from == to then return end
	local corner = Scaled(color, alpha)
	local steps = math.max(1, math.ceil(math.abs(to - from) / (math.pi / 32)))
	-- A whole circle's first and last triangles share an edge too.
	local whole = math.abs(to - from) >= 2 * math.pi - 1e-9
	uvRect = uvRect or { left = center.x - radius, top = center.y - radius, width = 2 * radius, height = 2 * radius }
	local function UV(x, y)
		return (x - uvRect.left) / uvRect.width, (y - uvRect.top) / uvRect.height
	end
	local function Point(angle)
		local x, y = center.x + radius * math.sin(angle), center.y - radius * math.cos(angle)
		return x, y, UV(x, y)
	end
	local cu, cv = UV(center.x, center.y)
	for step = 1, steps do
		local x1, y1, u1, v1 = Point(from + (to - from) * (step - 1) / steps)
		local x2, y2, u2, v2 = Point(from + (to - from) * step / steps)
		self:Add({
			pos = { center.x, center.y, x1, y1, x2, y2 },
			uv = { cu, cv, u1, v1, u2, v2 },
			colors = { corner, corner, corner },
			blend = blend,
			image = image,
			-- Edges: centre to the step's start, the arc, its end to the centre.
			edges = { (step > 1 or whole) and "open" or "soft", "soft", (step < steps or whole) and "closed" or "soft" },
		})
	end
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

-- Each quad mask is { rect, image (a PNG path or nil), uv, shape, alpha,
-- wrapH, wrapV }; wowproof.rasterize multiplies the quad's alpha by them.
function Context:PushMasks(masks)
	if not masks then return false end
	self:Quads()
	local quadMasks = {}
	for index, mask in ipairs(masks) do
		quadMasks[index] = {
			rect = mask.rect,
			image = mask.image and mask.image.id,
			uv = CornerUV(mask.coords),
			shape = mask.shape,
			alpha = mask.alpha,
			wrapH = mask.wrapH,
			wrapV = mask.wrapV,
		}
	end
	self.maskStack[#self.maskStack + 1] = quadMasks
	return true
end

function Context:PopMasks()
	self.maskStack[#self.maskStack] = nil
end

-- The group's colour at each corner of target: its tint, or its gradient
-- over the whole texture's rect, so nine-slice pieces share one gradient.
-- The group's colour at each of quad corners (8 values, UL, LL, UR, LR).
function Context:GroupColors(corners)
	local group = self.groups[#self.groups] or {}
	local alpha, gradient = group.alpha or 1, group.gradient
	if not gradient then
		local color = Scaled(Multiply(WHITE, group.tint), alpha)
		return { color, color, color, color }
	end
	local rect, from, to = gradient.rect, gradient.from, gradient.to
	local function At(x, y)
		-- Like SetGradient: horizontal runs left to right, vertical bottom to top.
		local f = gradient.vertical and (rect.top + rect.height - y) / math.max(rect.height, 1e-9)
			or (x - rect.left) / math.max(rect.width, 1e-9)
		f = Clamp(f)
		local color = {}
		for index = 1, 4 do color[index] = (from[index] or 1) * (1 - f) + (to[index] or 1) * f end
		return Scaled(color, alpha)
	end
	return { At(corners[1], corners[2]), At(corners[3], corners[4]), At(corners[5], corners[6]), At(corners[7], corners[8]) }
end

function Context:DrawImagePiece(image, target, source)
	if target.width <= 0 or target.height <= 0 or source.width <= 0 or source.height <= 0 then return end
	local width, height = image.width or 1, image.height or 1
	local left, right = source.left / width, (source.left + source.width) / width
	local top, bottom = source.top / height, (source.top + source.height) / height
	self:Add({
		pos = Corners(target),
		uv = { left, top, left, bottom, right, top, right, bottom },
		colors = self:GroupColors(Corners(target)),
		image = image.id,
	})
end

-- Texture coordinates past 0-1 repeat the image, or stretch its edge with clamp.
function Context:DrawImageAffine(image, rect, coords, clamp)
	if rect.width <= 0 or rect.height <= 0 then return end
	self:DrawImageQuad(image, Corners(rect), coords, clamp)
end

function Context:DrawImageQuad(image, corners, coords, clamp)
	self:Add({ pos = corners, uv = CornerUV(coords), colors = self:GroupColors(corners), image = image.id, wrap = not clamp })
end

function Context:DrawPlaceholder(rect, alpha)
	local color = Paint.PLACEHOLDER_COLOR
	self:FillRect(rect, color, alpha)
	for _, edge in ipairs(Edges(rect, 0.5)) do self:FillRect(edge, { color[1], color[2], color[3], 0.5 }, alpha) end
end

-- Text

local Glyphs

-- Stroke radius of OUTLINE and THICKOUTLINE, in UI units.
local OUTLINE_RADIUS, THICK_OUTLINE_RADIUS = 0.75, 1.5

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

-- The measured layout of a font string, at the device pixel size it draws at.
-- Glyphs at the device pixel size round their advances apart from the UI
-- unit size the client (and wowmock) measure at: text that fits its width at
-- the UI scale gets its bound stretched by the same ratio, so a font string
-- sized to its own text draws all of it.
function Context:TextLayout(region, text, rect)
	local path = self.fontFile(text.font)
	local effective = self.layout:Scale(region)
	if not path then return nil, effective end
	local options = {
		text = text.text,
		file = path,
		height = text.size or 12,
		scale = self.scale * effective,
		width = rect.width / effective,
		maxHeight = rect.height / effective,
		wordWrap = text.wordWrap,
		nonSpaceWrap = text.nonSpaceWrap,
		maxLines = text.maxLines,
		spacing = text.spacing,
		color = text.color or Paint.DEFAULT_TEXT_COLOR,
		namedColor = self.adapter.NamedColor,
		iconSize = function(icon, height) return self:IconSize(icon, height) end,
	}
	local layout = Text.Layout(options)
	if layout and layout.truncated and options.scale ~= effective then
		local measured = {}
		for key, value in pairs(options) do measured[key] = value end
		measured.scale = effective
		local atUiScale = Text.Layout(measured)
		if atUiScale and not atUiScale.truncated and atUiScale.unbounded > 0 and layout.unbounded > atUiScale.unbounded then
			options.width = options.width * layout.unbounded / atUiScale.unbounded
			layout = Text.Layout(options)
		end
	end
	return layout, effective
end

-- Like the client, a font string draws in passes: its shadow at the shadow
-- offset, then the outline, then the glyphs. Text stays inside its region's
-- width (with room for the shadow and outline); the line limit cuts it below.
-- `text` replaces the region's own Text (a cooldown's countdown).
function Context:DrawText(region, rect, alpha, text)
	text = text or self.adapter.Text(region)
	if not text or text.text == nil or tostring(text.text) == "" then return end
	local layout, effective = self:TextLayout(region, text, rect)
	if not layout then
		self:DrawPlaceholder(rect, alpha)
		return
	end
	Glyphs = Glyphs or require("wowproof.glyphs")
	local scale = self.scale
	local flags = text.flags or ""
	local outline = flags:find("OUTLINE", 1, true)
		and layout.scale * (flags:find("THICK", 1, true) and THICK_OUTLINE_RADIUS or OUTLINE_RADIUS) or nil
	local shadow = text.shadow
	if shadow and shadow.x == 0 and shadow.y == 0 then shadow = nil end
	local shadowX = shadow and math.floor(shadow.x * effective * scale + 0.5) / scale or 0
	local shadowY = shadow and math.floor(-shadow.y * effective * scale + 0.5) / scale or 0
	local pad = math.abs(shadowX) + (outline or 0) / scale + 1 / scale
	-- A line stretched to fit (TextLayout) may run past the rect by its rounding.
	for _, line in ipairs(layout.lines) do pad = math.max(pad, line.width * effective - rect.width + 1 / scale) end
	self:PushClip({ left = rect.left - pad, top = rect.top - 1e6, width = rect.width + pad * 2, height = 2e6 })

	local lineHeight, spacing = layout.lineHeight * effective, layout.spacing * effective
	local block = layout.height * effective
	local top = rect.top + (rect.height - block) / 2
	if text.justifyV == "TOP" then top = rect.top elseif text.justifyV == "BOTTOM" then top = rect.top + rect.height - block end
	local justify = text.justifyH or "CENTER"
	local passes = {}
	if shadow then passes[#passes + 1] = { x = shadowX, y = shadowY, color = shadow.color, stroked = outline } end
	if outline then passes[#passes + 1] = { x = 0, y = 0, color = BLACK, stroked = outline } end
	passes[#passes + 1] = { x = 0, y = 0 }
	for _, pass in ipairs(passes) do
		for index, line in ipairs(layout.lines) do
			local lineTop = top + (index - 1) * (lineHeight + spacing)
			local baseline = math.floor((lineTop + layout.ascent * effective) * scale + 0.5) / scale + pass.y
			local width = line.width * effective
			local left = rect.left
			if justify == "CENTER" then left = rect.left + (rect.width - width) / 2 elseif justify == "RIGHT" then left = rect.left + rect.width - width end
			local pen = math.floor(left * scale + 0.5)
			for _, placed in ipairs(line.items) do
				local item = placed.item
				if item.icon then
					if not pass.color then
						local iconWidth, iconHeight = item.width * effective, item.height * effective
						local middle = lineTop + lineHeight / 2
						self:PaintTexture(item.icon.texture, {
							left = (pen + placed.x) / scale + item.icon.x * effective, top = middle - iconHeight / 2 - item.icon.y * effective,
							width = iconWidth, height = iconHeight,
						}, alpha)
					end
				else
					local bitmap = pass.stroked and Glyphs.Stroked(layout.sized, item.glyph, pass.stroked) or item.glyph
					self:GlyphQuad(bitmap, math.floor(pen + placed.x + 0.5) / scale + pass.x, baseline, pass.color or item.color, alpha)
				end
			end
		end
	end
	self:PopClip()
end

-- Cooldowns

-- CooldownFrameTemplate's swipe colour, for a cooldown without its own.
local SWIPE_COLOR = { 0, 0, 0, 0.64 }
-- The client's older edge art, for an edge texture that can't be loaded
-- (the art mirror lacks CooldownFrameTemplate's). Without either, the edge is
-- a line this share of the frame wide, in gold.
local CLASSIC_EDGE = "Interface\\Cooldown\\edge"
local EDGE_WIDTH, EDGE_COLOR = 1 / 16, { 1, 0.85, 0.4, 1 }
local COUNTDOWN_FONT = { "Fonts\\FRIZQT__.TTF", 16, "OUTLINE" }

-- The share of a cooldown's duration that has passed at its `now`, or nil
-- when it has none, is cleared or has finished.
local function CooldownShare(cooldown)
	local start, duration = cooldown.start, cooldown.duration
	if type(start) ~= "number" or type(duration) ~= "number" or duration <= 0 then return nil end
	local elapsed = math.max(0, (cooldown.now - start) * (cooldown.modRate or 1))
	if elapsed >= duration then return nil end
	return elapsed / duration, duration - elapsed
end
Quads.CooldownShare = CooldownShare

-- The countdown number: seconds below a minute, then minutes, hours and
-- days, each rounded up.
local function Countdown(remaining)
	for _, unit in ipairs({ { 86400, "d" }, { 3600, "h" }, { 60, "m" } }) do
		if remaining >= unit[1] then return math.ceil(remaining / unit[1]) .. unit[2] end
	end
	return tostring(math.ceil(remaining))
end
Quads.Countdown = Countdown

-- A rect around the centre, (left, top, right, bottom) in UI units before
-- turning, turned clockwise by `angle` radians: 8 corner values.
local function TurnedCorners(center, angle, left, top, right, bottom)
	local cos, sin = math.cos(angle), math.sin(angle)
	local corners = {}
	for index, corner in ipairs({ { left, top }, { left, bottom }, { right, top }, { right, bottom } }) do
		corners[index * 2 - 1] = center.x + corner[1] * cos - corner[2] * sin
		corners[index * 2] = center.y + corner[1] * sin + corner[2] * cos
	end
	return corners
end

-- Like the client: the swipe darkens what remains, clockwise from 12 o'clock
-- behind the hand (what has passed with SetReverse); the edge is its texture
-- on a frame-sized quad turned to the hand; the countdown number is centred.
function Context:DrawCooldown(region, rect, alpha)
	local cooldown = self.adapter.Cooldown and self.adapter.Cooldown(region)
	local share, remaining
	if cooldown then share, remaining = CooldownShare(cooldown) end
	if not share then return end
	local center = { x = rect.left + rect.width / 2, y = rect.top + rect.height / 2 }
	local hand = share * 2 * math.pi
	self:PushClip(rect)
	if cooldown.drawSwipe then
		local from, to = hand, 2 * math.pi
		if cooldown.reverse then from, to = 0, hand end
		local image = cooldown.swipeTexture and self:TextureImage({ file = cooldown.swipeTexture })
		local radius = math.sqrt(rect.width ^ 2 + rect.height ^ 2) / 2
		self:FillWedge(center, radius, from, to, cooldown.swipeColor or SWIPE_COLOR, alpha, nil,
			image and image.width and image.id or nil, rect)
	end
	if cooldown.drawEdge then
		local scale = cooldown.edgeScale or 1
		local halfWidth, halfHeight = rect.width / 2 * scale, rect.height / 2 * scale
		local image = cooldown.edgeTexture and self:TextureImage({ file = cooldown.edgeTexture })
		if not (image and image.width) then image = self:TextureImage({ file = CLASSIC_EDGE }) end
		if image and image.width then
			local corners = TurnedCorners(center, hand, -halfWidth, -halfHeight, halfWidth, halfHeight)
			local color = Scaled(cooldown.edgeColor or WHITE, alpha)
			self:Add({ pos = corners, uv = FULL_UV, colors = { color, color, color, color }, image = image.id })
		else
			local half = rect.width * EDGE_WIDTH / 2
			self:FillQuad(TurnedCorners(center, hand, -half, -halfHeight, half, 0), { cooldown.edgeColor or EDGE_COLOR }, alpha)
		end
	end
	self:PopClip()
	if not cooldown.hideCountdownNumbers then
		local font = cooldown.countdownFont or COUNTDOWN_FONT
		self:DrawText(region, rect, alpha, {
			text = Countdown(remaining), font = font[1], size = font[2], flags = font[3], color = WHITE,
		})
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
	local function Masks(masks)
		local parts = {}
		for index, mask in ipairs(masks or {}) do
			local rect = mask.rect
			local image = mask.image and (mask.image:match("[^/]+$") or mask.image) or mask.shape
			parts[index] = string.format(" mask=%s:%s", List({ rect.left, rect.top, rect.width, rect.height }), image)
		end
		return table.concat(parts)
	end
	for _, quad in ipairs(scene.quads) do
		local colors = {}
		for index, color in ipairs(quad.colors) do colors[index] = List(color) end
		local image = type(quad.image) == "table" and "glyph" or quad.image or "-"
		out[#out + 1] = string.format("pos=%s uv=%s colors=%s blend=%s%s image=%s%s%s", List(quad.pos), List(quad.uv),
			table.concat(colors, "/"), quad.blend or "BLEND",
			quad.desaturation and (" desaturation=" .. Paint.Number(quad.desaturation)) or "",
			image:match("[^/]+$") or image,
			quad.clip and (" clip=" .. List({ quad.clip.left, quad.clip.top, quad.clip.width, quad.clip.height })) or "",
			Masks(quad.masks))
	end
	return table.concat(out, "\n") .. "\n"
end

return Quads
