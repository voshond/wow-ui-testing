local Scene = require("wowproof.scene")
local Layout = require("wowproof.layout")
local Tree = require("wowproof.tree")
local Markup = require("wowproof.markup")

local Paint = {}

local DEFAULT_BAR_COLOR = { 0.2, 0.7, 0.3, 1 }
local DEFAULT_TEXT_COLOR = { 1, 1, 1, 1 }
local PLACEHOLDER_COLOR = { 0.42, 0.45, 0.5, 0.25 }
-- A Minimap's map: the client draws terrain, the renderer one plain colour.
local MINIMAP_COLOR = { 0.33, 0.38, 0.27, 1 }

local function Number(value)
	if math.abs(value) < 0.005 then return "0" end
	local text = string.format("%.2f", value):gsub("%.?0+$", "")
	return text
end
Paint.Number = Number

local function Escape(text)
	return (tostring(text):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
end
Paint.Escape = Escape

local function Clamp(value)
	if value < 0 then return 0 end
	if value > 1 then return 1 end
	return value
end

local function Rgb(color)
	return string.format("rgb(%d,%d,%d)",
		math.floor(Clamp(color[1] or 0) * 255 + 0.5),
		math.floor(Clamp(color[2] or 0) * 255 + 0.5),
		math.floor(Clamp(color[3] or 0) * 255 + 0.5))
end

local function Multiply(color, tint)
	if not tint then return color end
	return {
		(color[1] or 1) * (tint[1] or 1),
		(color[2] or 1) * (tint[2] or 1),
		(color[3] or 1) * (tint[3] or 1),
		(color[4] or 1) * (tint[4] or 1),
	}
end

local function RectAttributes(rect)
	return string.format('x="%s" y="%s" width="%s" height="%s"',
		Number(rect.left), Number(rect.top), Number(math.max(rect.width, 0)), Number(math.max(rect.height, 0)))
end

local function Fill(color, alpha)
	return string.format('fill="%s" fill-opacity="%s"', Rgb(color), Number(Clamp((color[4] or 1) * alpha)))
end

local function Union(a, b)
	if not a then return { left = b.left, top = b.top, width = b.width, height = b.height } end
	local left, top = math.min(a.left, b.left), math.min(a.top, b.top)
	local right = math.max(a.left + a.width, b.left + b.width)
	local bottom = math.max(a.top + a.height, b.top + b.height)
	return { left = left, top = top, width = right - left, height = bottom - top }
end

local function Intersect(a, b)
	local left, top = math.max(a.left, b.left), math.max(a.top, b.top)
	local right = math.min(a.left + a.width, b.left + b.width)
	local bottom = math.min(a.top + a.height, b.top + b.height)
	if right <= left or bottom <= top then return nil end
	return { left = left, top = top, width = right - left, height = bottom - top }
end

local function Contains(outer, inner)
	return inner.left >= outer.left and inner.top >= outer.top
		and inner.left + inner.width <= outer.left + outer.width
		and inner.top + inner.height <= outer.top + outer.height
end

local Context = {}
Context.__index = Context

function Context:Define(markup)
	self.nextId = self.nextId + 1
	local id = "d" .. self.nextId
	self.defs[#self.defs + 1] = markup:gsub("{id}", id)
	return id
end

function Context:Emit(markup)
	self.body[#self.body + 1] = markup
end

function Context:Visible(region)
	local node = region
	while node do
		if not self.adapter.Shown(node) then return false end
		if node == self.root then return true end
		node = self.adapter.Parent(node)
	end
	return true
end

-- Like the client, the HIGHLIGHT layer draws only while the mouse is over its
-- frame (the adapter's Hovered). Without Hovered no frame is hovered.
function Context:Lit(region)
	if not Scene.IsRegion(self.adapter, region) or self.adapter.Layer(region) ~= "HIGHLIGHT" then return true end
	local frame = self.adapter.Parent(region)
	return frame ~= nil and self.adapter.Hovered ~= nil and self.adapter.Hovered(frame) == true
end

-- A UI unit value moved down to the device pixel at or before it.
function Context:PixelFloor(value)
	return math.floor(value * self.scale + 1e-6) / self.scale
end

local function PixelRound(value, scale)
	return math.floor(value * scale + 0.5) / scale
end

-- Like the client, a texture's edges round to device pixels (the snapshot
-- scale per UI unit), unless it opts out (SetSnapToPixelGrid(false)).
function Context:Snap(region, rect)
	if self.adapter.SnapsToPixelGrid and not self.adapter.SnapsToPixelGrid(region) then return rect end
	local scale = self.scale
	local left, top = PixelRound(rect.left, scale), PixelRound(rect.top, scale)
	return {
		left = left, top = top,
		width = PixelRound(rect.left + rect.width, scale) - left,
		height = PixelRound(rect.top + rect.height, scale) - top,
	}
end

-- An edit box's text inside its text insets.
function Context:DrawEditBox(region, rect, alpha)
	local text = self.adapter.Text(region)
	if not text then return end
	local insets, scale = text.insets or {}, self.layout:Scale(region)
	local left, right = (insets.left or 0) * scale, (insets.right or 0) * scale
	local top, bottom = (insets.top or 0) * scale, (insets.bottom or 0) * scale
	local inner = { left = rect.left + left, top = rect.top + top, width = rect.width - left - right, height = rect.height - top - bottom }
	if inner.width <= 0 or inner.height <= 0 then return end
	self:DrawText(region, inner, alpha, text)
end

function Context:EffectiveAlpha(region)
	local alpha, node = 1, region
	while node do
		alpha = alpha * (self.adapter.Alpha(node) or 1)
		if node == self.root or self.adapter.IgnoresParentAlpha(node) then break end
		node = self.adapter.Parent(node)
	end
	return alpha
end

function Context:Clip(region)
	local cached = self.clips[region]
	if cached ~= nil then return cached or nil end
	local parent = region ~= self.root and self.adapter.Parent(region)
	local clip
	if parent then
		clip = self:Clip(parent)
		local parentRect = self.adapter.ClipsChildren and self.adapter.ClipsChildren(parent) and self.layout:Rect(parent)
		if parentRect then
			if clip then
				clip = Intersect(clip, parentRect) or { left = parentRect.left, top = parentRect.top, width = 0, height = 0 }
			else
				clip = parentRect
			end
		end
	end
	self.clips[region] = clip or false
	return clip
end

function Context:ClipPath(clip)
	local key = string.format("%s,%s,%s,%s", Number(clip.left), Number(clip.top), Number(clip.width), Number(clip.height))
	if not self.clipIds[key] then
		self.clipIds[key] = self:Define(string.format('<clipPath id="{id}"><rect %s/></clipPath>', RectAttributes(clip)))
	end
	return self.clipIds[key]
end

function Context:Strata(region)
	local node = region
	while node do
		local strata = self.adapter.Strata(node)
		if strata then return Scene.STRATA_INDEX[strata] or Scene.STRATA_INDEX.MEDIUM end
		node = self.adapter.Parent(node)
	end
	return Scene.STRATA_INDEX.MEDIUM
end

function Context:SortKey(region)
	local adapter = self.adapter
	local isRegion = Scene.IsRegion(adapter, region)
	local frame = isRegion and adapter.Parent(region) or region
	local layer, sublevel = adapter.Layer(region)
	if not isRegion then layer = "ARTWORK" end
	return {
		self:Strata(frame),
		frame and adapter.Level(frame) or 0,
		Scene.LAYER_INDEX[layer or "ARTWORK"] or Scene.LAYER_INDEX.ARTWORK,
		sublevel or 0,
		adapter.Order(region),
	}
end

local function CompareKeys(a, b)
	for index = 1, #a.key do
		if a.key[index] ~= b.key[index] then return a.key[index] < b.key[index] end
	end
	return false
end

function Context:Collect(region, out)
	out[#out + 1] = region
	for _, child in ipairs(self.adapter.Children(region)) do self:Collect(child, out) end
	return out
end

local GRADIENT = '<linearGradient id="{id}" x1="%s" y1="%s" x2="%s" y2="%s">'
	.. '<stop offset="0" stop-color="%s" stop-opacity="%s"/><stop offset="1" stop-color="%s" stop-opacity="%s"/>'
	.. '</linearGradient>'

function Context:ImageDef(key, load)
	local cached = self.images[key]
	if cached ~= nil then return cached or nil end
	local href, width, height, rect, tiles = load()
	if not href then
		self.images[key] = false
		return nil
	end
	local id = self:Define(string.format('<image id="{id}" width="%s" height="%s" preserveAspectRatio="none" href="%s"/>',
		Number(width or 1), Number(height or 1), href))
	local image = { id = id, width = width, height = height, rect = rect, tiles = tiles }
	self.images[key] = image
	return image
end

local function AtlasCoords(coords, rect)
	if not coords or #coords < 4 then return nil end
	local width, height = rect.right - rect.left, rect.bottom - rect.top
	local function U(value) return (value - rect.left) / width end
	local function V(value) return (value - rect.top) / height end
	if #coords >= 8 then
		local mapped = {}
		for index = 1, 8, 2 do mapped[index], mapped[index + 1] = U(coords[index]), V(coords[index + 1]) end
		return mapped
	end
	return { U(coords[1]), U(coords[2]), V(coords[3]), V(coords[4]) }
end
Paint.AtlasCoords = AtlasCoords

function Context:TextureImage(texture)
	if texture.atlas then
		local atlas = texture.atlas
		local image = self:ImageDef("atlas:" .. atlas, function() return self.atlas(atlas) end)
		if image then return image, AtlasCoords(texture.texCoords, image.rect) end
	end
	local file = texture.file
	if not file then return nil end
	return self:ImageDef(file, function() return self.image(file) end), texture.texCoords
end

function Context:DrawImagePiece(image, target, source)
	if target.width <= 0 or target.height <= 0 or source.width <= 0 or source.height <= 0 then return end
	self:Emit(string.format('<svg %s viewBox="%s %s %s %s" preserveAspectRatio="none" overflow="hidden"><use href="#%s"/></svg>',
		RectAttributes(target), Number(source.left), Number(source.top), Number(source.width), Number(source.height), image.id))
end

local function SourceRect(coords, width, height)
	if not coords or #coords < 4 then return { left = 0, top = 0, width = width, height = height } end
	local xs, ys = { coords[1], coords[2] }, { coords[3], coords[4] }
	if #coords >= 8 then
		xs = { coords[1], coords[3], coords[5], coords[7] }
		ys = { coords[2], coords[4], coords[6], coords[8] }
	end
	local left, right = math.min(unpack(xs)), math.max(unpack(xs))
	local top, bottom = math.min(unpack(ys)), math.max(unpack(ys))
	return { left = left * width, top = top * height, width = (right - left) * width, height = (bottom - top) * height }
end
Paint.SourceRect = SourceRect

local function Corners(coords)
	if #coords >= 8 then
		return { coords[1], coords[2] }, { coords[3], coords[4] }, { coords[5], coords[6] }
	end
	local left, right, top, bottom = coords[1], coords[2], coords[3], coords[4]
	return { left, top }, { left, bottom }, { right, top }, { right, bottom }
end

-- Maps coordinates in a texture's own UV space (8 values, as a status bar's
-- Layout:FillRect gives them) through the coordinates it shows (nil for all
-- of it), so a fill crops an atlas or a SetTexCoord region, not the file.
local function MapCoords(base, coords)
	local upperLeft, lowerLeft, upperRight, lowerRight = Corners(base or { 0, 1, 0, 1 })
	local mapped = {}
	for index = 1, 8, 2 do
		local s, t = coords[index], coords[index + 1]
		for axis = 1, 2 do
			mapped[index + axis - 1] = upperLeft[axis] * (1 - s) * (1 - t) + upperRight[axis] * s * (1 - t)
				+ lowerLeft[axis] * (1 - s) * t + lowerRight[axis] * s * t
		end
	end
	return mapped
end
Paint.MapCoords = MapCoords

-- SetRotation: the shown coordinates turned counterclockwise by `radians`
-- around `point` ({ x, y } fractions of what they show, the centre when nil).
local function RotateCoords(coords, radians, point)
	local cos, sin = math.cos(radians), math.sin(radians)
	local px, py = point and point.x or 0.5, point and point.y or 0.5
	local turned = {}
	for index, corner in ipairs({ { 0, 0 }, { 0, 1 }, { 1, 0 }, { 1, 1 } }) do
		local dx, dy = corner[1] - px, corner[2] - py
		turned[index * 2 - 1] = px + dx * cos - dy * sin
		turned[index * 2] = py + dx * sin + dy * cos
	end
	return MapCoords(coords, turned)
end
Paint.RotateCoords = RotateCoords

-- Whether a texture repeats past its edges (SetTexture's REPEAT wrap mode).
local function Repeats(texture)
	local function Repeat(wrap) return wrap == true or (type(wrap) == "string" and wrap:upper() == "REPEAT") end
	return Repeat(texture.wrapH) or Repeat(texture.wrapV)
end

-- Whether texture coordinates reach past 0-1.
local function Tiles(coords)
	for _, value in ipairs(coords or {}) do
		if value < 0 or value > 1 then return true end
	end
	return false
end

-- A line's quad corners (upper left, lower left, upper right, lower right):
-- U runs from its start to its end, V across its thickness.
local function LineCorners(ends)
	local dx, dy = ends[3] - ends[1], ends[4] - ends[2]
	local length = math.sqrt(dx * dx + dy * dy)
	if length <= 0 or ends.thickness <= 0 then return nil end
	local nx, ny = dy / length * ends.thickness / 2, -dx / length * ends.thickness / 2
	return { ends[1] + nx, ends[2] + ny, ends[1] - nx, ends[2] - ny, ends[3] + nx, ends[4] + ny, ends[3] - nx, ends[4] - ny }
end
Paint.LineCorners = LineCorners

-- Quad corners (8 values: upper left, lower left, upper right, lower right)
-- turned counterclockwise on screen by `radians` around (x, y).
local function TurnCorners(corners, radians, x, y)
	local cos, sin = math.cos(radians), math.sin(radians)
	local turned = {}
	for index = 1, 8, 2 do
		local dx, dy = corners[index] - x, corners[index + 1] - y
		turned[index], turned[index + 1] = x + dx * cos + dy * sin, y - dx * sin + dy * cos
	end
	return turned
end
Paint.TurnCorners = TurnCorners

-- Corner colours (upper left, lower left, upper right, lower right) of a
-- gradient: like SetGradient, horizontal runs left to right, vertical bottom to top.
local function GradientCorners(from, to, vertical)
	return vertical and { to, from, to, from } or { from, from, to, to }
end
Paint.GradientCorners = GradientCorners

local function NeedsAffine(coords)
	if not coords or #coords < 4 then return false end
	if Tiles(coords) then return true end
	local upperLeft, lowerLeft, upperRight = Corners(coords)
	return upperLeft[2] ~= upperRight[2] or upperLeft[1] ~= lowerLeft[1]
		or upperRight[1] < upperLeft[1] or lowerLeft[2] < upperLeft[2]
end
Paint.NeedsAffine = NeedsAffine

local MAX_TILE = 8192

local function AffineTransform(rect, coords, width, height)
	local upperLeft, lowerLeft, upperRight = Corners(coords)
	local ax, ay = upperRight[1] - upperLeft[1], upperRight[2] - upperLeft[2]
	local bx, by = lowerLeft[1] - upperLeft[1], lowerLeft[2] - upperLeft[2]
	local det = ax * by - bx * ay
	if math.abs(det) < 1e-9 then return nil end
	local w, h = rect.width, rect.height
	local tileWidth = math.sqrt((w * by / det) ^ 2 + (h * ay / det) ^ 2)
	local tileHeight = math.sqrt((w * bx / det) ^ 2 + (h * ax / det) ^ 2)
	if tileWidth < 0.01 or tileHeight < 0.01 or tileWidth > MAX_TILE or tileHeight > MAX_TILE then return nil end
	return {
		w * by / det / width,
		h * -ay / det / width,
		w * -bx / det / height,
		h * ax / det / height,
		rect.left - w * (by * upperLeft[1] - bx * upperLeft[2]) / det,
		rect.top - h * (ax * upperLeft[2] - ay * upperLeft[1]) / det,
	}
end
Paint.AffineTransform = AffineTransform

-- Like SetHorizTile and SetVertTile (and an atlas that tiles), the texture
-- coordinates of a tiling texture: it repeats at one texel per UI unit of its
-- region (texture.scale per texel on screen). Nil when it doesn't tile.
local function TileCoords(texture, image, rect, coords)
	local tileH, tileV = texture.tileH, texture.tileV
	if tileH == nil then tileH = image.tiles and image.tiles.h end
	if tileV == nil then tileV = image.tiles and image.tiles.v end
	if not (tileH or tileV) then return nil end
	local source = SourceRect(coords, 1, 1)
	local left, top = source.left, source.top
	local right, bottom = left + source.width, top + source.height
	local texel = texture.scale or 1
	if tileH then left, right = 0, rect.width / texel / image.width end
	if tileV then top, bottom = 0, rect.height / texel / image.height end
	return { left, right, top, bottom }
end
Paint.TileCoords = TileCoords

-- Most pieces a tiled nine-slice span repeats into; past it, it stretches.
local MAX_SLICE_TILES = 256

-- One axis of a nine-slice: { start, length, sourceStart, sourceLength } for
-- each piece. Margins are texels, `texel` UI units each; corners shrink to fit
-- a short side. A tiled middle repeats at its own size, the last piece cut.
local function SliceSpans(start, length, sourceLength, low, high, texel, tiled)
	local lowTarget, highTarget = low * texel, high * texel
	local fit = math.min(1, length / math.max(lowTarget + highTarget, 1e-9))
	lowTarget, highTarget = lowTarget * fit, highTarget * fit
	local middle, middleSource = length - lowTarget - highTarget, sourceLength - low - high
	local spans = { { start, lowTarget, 0, low } }
	local tile = middleSource * texel
	if tiled and tile > 0 and middle / tile <= MAX_SLICE_TILES then
		local offset = 0
		while offset < middle - 1e-9 do
			local piece = math.min(tile, middle - offset)
			spans[#spans + 1] = { start + lowTarget + offset, piece, low, middleSource * piece / tile }
			offset = offset + piece
		end
	else
		spans[#spans + 1] = { start + lowTarget, middle, low, middleSource }
	end
	spans[#spans + 1] = { start + length - highTarget, highTarget, sourceLength - high, high }
	return spans
end

function Context:DrawImageAffine(image, rect, coords)
	if rect.width <= 0 or rect.height <= 0 then return end
	local matrix = AffineTransform(rect, coords, image.width, image.height)
	if not matrix then return end
	local values = {}
	for index, value in ipairs(matrix) do values[index] = string.format("%.6g", value) end
	local id = self:Define(string.format(
		'<pattern id="{id}" patternUnits="userSpaceOnUse" width="%s" height="%s" patternTransform="matrix(%s)"><use href="#%s"/></pattern>',
		Number(image.width), Number(image.height), table.concat(values, " "), image.id))
	self:Emit(string.format('<rect %s fill="url(#%s)"/>', RectAttributes(rect), id))
end

function Context:DrawNineSlice(image, slice, rect, texel, tiled)
	texel = texel or 1
	local columns = SliceSpans(rect.left, rect.width, image.width, slice[1] or 0, slice[3] or 0, texel, tiled)
	local rows = SliceSpans(rect.top, rect.height, image.height, slice[2] or 0, slice[4] or 0, texel, tiled)
	for _, row in ipairs(rows) do
		for _, column in ipairs(columns) do
			self:DrawImagePiece(image,
				{ left = column[1], top = row[1], width = column[2], height = row[2] },
				{ left = column[3], top = row[3], width = column[4], height = row[4] })
		end
	end
end

function Context:DrawTexture(region, rect, alpha)
	local texture = self.adapter.Texture(region)
	if not texture then return end
	local corners
	if self.adapter.Type(region) == "Line" then
		local ends = self.layout:LineEnds(region)
		corners = ends and LineCorners(ends)
		if not corners then return end
	end
	-- A Rotation animation turns the region's quad, not its texture coordinates.
	local radians, x, y = self.layout:Rotation(region)
	if radians then
		local left, top, right, bottom = rect.left, rect.top, rect.left + rect.width, rect.top + rect.height
		corners = TurnCorners(corners or { left, top, left, bottom, right, top, right, bottom }, radians, x, y)
	end
	local copy = {}
	for key, value in pairs(texture) do copy[key] = value end
	-- The size of one texel in UI units, for nine-slice margins and tiling.
	copy.scale = self.layout:Scale(region)
	-- Like the client, an empty file path draws nothing (Titan's bar backdrop).
	if copy.file == "" then copy.file = nil end
	-- Like the client, a status bar sets its fill's texture coordinates
	-- itself, over any SetTexCoord on the fill.
	local bar = self.adapter.FillOf and self.adapter.FillOf(region)
	if bar then copy.texCoords, copy.fillCoords = nil, select(2, self.layout:FillRect(bar)) end
	texture = copy
	local masked = self:PushMasks(self:Masks(region))
	self:PaintTexture(texture, rect, alpha, corners)
	if masked then self:PopMasks() end
end

-- One mask { rect, image, coords, shape, alpha, wrapH, wrapV } from a mask
-- texture's rect and texture. `image` and `coords` are nil for a mask
-- without art; `shape` ("ellipse" for the client's round mask files, else
-- "rect") is what it draws then.
function Context:Mask(rect, texture)
	local image, coords
	if not texture.color and not Scene.IsSolidFile(texture.file) then image, coords = self:TextureImage(texture) end
	return {
		rect = rect,
		image = image and image.width and image or nil,
		coords = coords,
		shape = Scene.IsCircleMaskFile(texture.file) and "ellipse" or "rect",
		alpha = texture.color and Clamp(texture.color[4] or 1) or 1,
		wrapH = texture.wrapH,
		wrapV = texture.wrapV,
	}
end

-- The masks on a texture region (see Context:Mask), or nil for none.
function Context:Masks(region)
	local list = self.adapter.Masks and self.adapter.Masks(region)
	if not list or #list == 0 then return nil end
	local masks = {}
	for _, mask in ipairs(list) do
		local rect = self.layout:Rect(mask)
		if rect then masks[#masks + 1] = self:Mask(rect, self.adapter.Texture(mask) or {}) end
	end
	return #masks > 0 and masks or nil
end

-- The map a Minimap frame shows, in MINIMAP_COLOR, through its mask file:
-- round for the client's round masks, square for a solid file. Like the
-- client, the mask shapes only the map, not the Minimap's child frames.
function Context:DrawMinimap(info, rect, alpha)
	local masked = self:PushMasks({ self:Mask(rect, { file = info.mask }) })
	self:FillRect(rect, MINIMAP_COLOR, alpha)
	if masked then self:PopMasks() end
end

-- Drawing primitives. Everything above them (paint order, clipping, texture
-- coordinates, nine-slice, text layout) is shared; a backend overrides these.

local function BlendStyle(blend)
	return blend == "ADD" and ' style="mix-blend-mode:screen"' or ""
end

function Context:FillRect(rect, color, alpha, blend)
	self:Emit(string.format('<rect %s %s%s/>', RectAttributes(rect), Fill(color, alpha), BlendStyle(blend)))
end

-- A quad with corners (8 values: upper left, lower left, upper right, lower
-- right) in corner colours. The SVG backend fills it with the first colour.
function Context:FillQuad(corners, colors, alpha, blend)
	local points = {}
	for _, index in ipairs({ 1, 5, 7, 3 }) do points[#points + 1] = Number(corners[index]) .. "," .. Number(corners[index + 1]) end
	self:Emit(string.format('<polygon points="%s" %s%s/>', table.concat(points, " "), Fill(colors[1], alpha), BlendStyle(blend)))
end

-- An image mapped onto a quad's corners. The SVG backend draws its outline
-- in the placeholder colour; clamp (else it repeats) is for the quad backend.
function Context:DrawImageQuad(image, corners, coords, clamp)
	self:FillQuad(corners, { PLACEHOLDER_COLOR }, 1)
end

function Context:FillGradient(rect, from, to, vertical, alpha, blend)
	local id = self:Define(string.format(GRADIENT,
		"0", vertical and "1" or "0", vertical and "0" or "1", "0",
		Rgb(from), Number(Clamp((from[4] or 1) * alpha)), Rgb(to), Number(Clamp((to[4] or 1) * alpha))))
	self:Emit(string.format('<rect %s fill="url(#%s)"%s/>', RectAttributes(rect), id, BlendStyle(blend)))
end

-- group = { alpha, tint, blend, desaturation, gradient = { from, to, vertical,
-- rect } } for the image pieces drawn until EndGroup. SVG ignores the gradient.
function Context:BeginGroup(group)
	local filter = ""
	local tint = group.tint
	if tint then
		local id = self:Define(string.format(
			'<filter id="{id}" color-interpolation-filters="sRGB"><feColorMatrix type="matrix" values="%s 0 0 0 0 0 %s 0 0 0 0 0 %s 0 0 0 0 0 %s 0"/></filter>',
			Number(tint[1] or 1), Number(tint[2] or 1), Number(tint[3] or 1), Number(tint[4] or 1)))
		filter = string.format(' filter="url(#%s)"', id)
	elseif group.desaturation then
		local id = self:Define(string.format(
			'<filter id="{id}" color-interpolation-filters="sRGB"><feColorMatrix type="saturate" values="%s"/></filter>',
			Number(1 - group.desaturation)))
		filter = string.format(' filter="url(#%s)"', id)
	end
	self:Emit(string.format('<g opacity="%s"%s%s>', Number(Clamp(group.alpha)), filter, BlendStyle(group.blend)))
end

function Context:EndGroup()
	self:Emit("</g>")
end

-- Masks (a list from Context:Masks, or nil) apply to what draws until
-- PopMasks. The SVG backend draws no masks: PushMasks returns whether it
-- pushed any.
function Context:PushMasks()
	return false
end

function Context:PopMasks() end

function Context:PushClip(clip)
	self:Emit(string.format('<g clip-path="url(#%s)">', self:ClipPath(clip)))
end

function Context:PopClip()
	self:Emit("</g>")
end

-- Greys a colour by its luma, like the client's desaturation. It is linear in
-- the colour, so fills grey their corner colours.
local function Grey(color, amount)
	if amount <= 0 then return color end
	local r, g, b = color[1] or 1, color[2] or 1, color[3] or 1
	local luma = r * 0.299 + g * 0.587 + b * 0.114
	return { r + (luma - r) * amount, g + (luma - g) * amount, b + (luma - b) * amount, color[4] }
end
Paint.Grey = Grey

-- A solid colour over the rect, or over the quad corners when given.
function Context:FillShape(rect, corners, color, alpha, blend)
	if corners then
		self:FillQuad(corners, { color, color, color, color }, alpha, blend)
	else
		self:FillRect(rect, color, alpha, blend)
	end
end

-- Paints a texture over its rect, or over quad corners (a line's) when given.
-- A backend that sets tintsGradients multiplies a file texture by its
-- gradient, like the client; the others fill the gradient in its place.
function Context:PaintTexture(texture, rect, alpha, corners)
	local blend = texture.blend
	local desaturation = Clamp(texture.desaturation or 0)
	local gradient = texture.gradient
	local vertical = gradient ~= nil and gradient.orientation == "VERTICAL"
	local solid = texture.color or (Scene.IsSolidFile(texture.file) and { 1, 1, 1, 1 })
	local image, coords
	if not solid and (not gradient or self.tintsGradients) then image, coords = self:TextureImage(texture) end
	if gradient and not image then
		local base = solid or { 1, 1, 1, 1 }
		local from = Grey(Multiply(base, gradient.from), desaturation)
		local to = Grey(Multiply(base, gradient.to), desaturation)
		if corners then
			self:FillQuad(corners, GradientCorners(from, to, vertical), alpha, blend)
		else
			self:FillGradient(rect, from, to, vertical, alpha, blend)
		end
		return
	end
	if solid then
		self:FillShape(rect, corners, Grey(Multiply(solid, texture.vertexColor), desaturation), alpha, blend)
		return
	end
	if image and texture.fillCoords then coords = MapCoords(coords, texture.fillCoords) end
	if image then
		local rotated = texture.rotation and texture.rotation ~= 0
		if rotated then coords = RotateCoords(coords, texture.rotation, texture.rotationPoint) end
		self:BeginGroup({
			alpha = alpha, tint = texture.vertexColor, blend = blend,
			desaturation = desaturation > 0 and desaturation or nil,
			gradient = gradient and { from = gradient.from, to = gradient.to, vertical = vertical, rect = rect },
		})
		if corners then
			if image.width then self:DrawImageQuad(image, corners, coords, not Repeats(texture)) end
		elseif texture.slice and image.width then
			self:DrawNineSlice(image, texture.slice, rect, texture.scale, texture.sliceMode == "TILED")
		elseif not rotated and image.width and TileCoords(texture, image, rect, coords) then
			self:DrawImageAffine(image, rect, TileCoords(texture, image, rect, coords), false)
		elseif (rotated or NeedsAffine(coords)) and image.width then
			-- Coordinates past 0-1 tile (backdrop edges); a rotated texture
			-- stretches its edge texels past what it shows, unless it repeats.
			self:DrawImageAffine(image, rect, coords, not Repeats(texture) and (rotated or not Tiles(coords)))
		else
			self:DrawImagePiece(image, rect, SourceRect(coords, image.width or 1, image.height or 1))
		end
		self:EndGroup()
		return
	end
	if texture.vertexColor and texture.file then
		self:FillShape(rect, corners, Grey(texture.vertexColor, desaturation), alpha, blend)
		return
	end
	if texture.file or texture.atlas then
		if corners then
			self:FillQuad(corners, { PLACEHOLDER_COLOR }, alpha)
		else
			self:DrawPlaceholder(rect, alpha, texture.file or texture.atlas)
		end
	end
end

function Context:DrawPlaceholder(rect, alpha, title)
	self:Emit(string.format('<rect %s %s stroke="%s" stroke-opacity="0.5" stroke-dasharray="2 2"><title>%s</title></rect>',
		RectAttributes(rect), Fill(PLACEHOLDER_COLOR, alpha), Rgb(PLACEHOLDER_COLOR), Escape(title)))
end

local function CoverRect(source, target)
	if source.width <= 0 or source.height <= 0 or target.width <= 0 or target.height <= 0 then return source end
	local aspect = target.width / target.height
	if source.width / source.height > aspect then
		local width = source.height * aspect
		return { left = source.left + (source.width - width) / 2, top = source.top, width = width, height = source.height }
	end
	local height = source.width / aspect
	return { left = source.left, top = source.top + (source.height - height) / 2, width = source.width, height = height }
end
Paint.CoverRect = CoverRect

local function ModelSubject(info)
	return info.unit or info.file or (info.displayId and "display " .. info.displayId)
		or (info.creatureId and "creature " .. info.creatureId)
end
Paint.ModelSubject = ModelSubject

function Context:DrawModel(region, rect, alpha)
	local info = self.adapter.Model and self.adapter.Model(region)
	if not info then
		self:DrawPlaceholder(rect, alpha, "model: " .. self.adapter.Type(region))
		return
	end
	local subject = ModelSubject(info)
	alpha = alpha * Clamp(info.modelAlpha or 1)
	if not subject or alpha <= 0 then return end
	local art = self.model(info)
	if type(art) == "string" then art = { file = art } end
	local image
	if art and art.path then
		image = self:ImageDef("path:" .. art.path, function() return self.file(art.path) end)
	elseif art and art.file then
		image = self:ImageDef(art.file, function() return self.image(art.file) end)
	end
	if not image or not image.width then
		self:DrawPlaceholder(rect, alpha, "model: " .. subject)
		return
	end
	local desaturation = Clamp(info.desaturation or 0)
	self:BeginGroup({ alpha = alpha, desaturation = desaturation > 0 and desaturation or nil })
	self:DrawImagePiece(image, rect, CoverRect(SourceRect(art.texCoords, image.width, image.height), rect))
	self:EndGroup()
end

-- The SVG backend draws no cooldowns; the quad backend does.
function Context:DrawCooldown() end

function Context:DrawBar(region, alpha)
	local bar = self.adapter.Bar(region)
	local fill = bar and self.layout:FillRect(region)
	if not fill or fill.width <= 0 or fill.height <= 0 then return end
	local color = bar.color or DEFAULT_BAR_COLOR
	self:FillRect(fill, color, alpha)
end

local ANCHORS = { LEFT = "start", CENTER = "middle", RIGHT = "end" }

local GLYPH_WIDTH = 0.62

local Segments = Markup.Segments
Paint.Segments = Segments
Paint.InlineTexture = Markup.InlineTexture
Paint.InlineAtlas = Markup.InlineAtlas

local GLYPH_CLASSES = {
	{ "[ ijlI%.,:;'!|]", 0.28 },
	{ "[ft%(%)%[%]r]", 0.36 },
	{ "%d", 0.56 },
	{ "[%l%-]", 0.52 },
	{ "[%uw]", 0.66 },
}

local function TextWidth(text, size)
	local width = 0
	for glyph in text:gmatch("[^\128-\191][\128-\191]*") do
		local factor = GLYPH_WIDTH
		for _, class in ipairs(GLYPH_CLASSES) do
			if glyph:find("^" .. class[1] .. "$") then
				factor = class[2]
				break
			end
		end
		width = width + factor * size
	end
	return width
end
Paint.TextWidth = TextWidth

function Context:IconSize(icon, size)
	local height = icon.height or size
	if icon.width then return icon.width, height end
	local image = icon.texture.atlas and self:TextureImage(icon.texture)
	if image and image.width and image.height and image.height > 0 then return height * image.width / image.height, height end
	return height, height
end

local function Chunks(segments)
	local chunks, current = {}, nil
	for _, segment in ipairs(segments) do
		if segment.icon then
			chunks[#chunks + 1] = { icon = segment.icon }
			current = nil
		else
			if not current then
				current = { segments = {} }
				chunks[#chunks + 1] = current
			end
			current.segments[#current.segments + 1] = segment
		end
	end
	return chunks
end

function Context:TextMarkup(x, y, style, anchor, spans, extra)
	-- xml:space keeps the spaces at colour-run edges ("Thrall |r|cff..Guild Master").
	return string.format(
		'<text xml:space="preserve" x="%s" y="%s" font-family="%s" font-weight="%d" font-size="%s" text-anchor="%s" dominant-baseline="central"%s%s>%s</text>',
		Number(x), Number(y), Escape(style.family or "sans-serif"), style.weight or 400, Number(style.size),
		anchor, style.stroke, extra or "", table.concat(spans))
end

local function Spans(segments, alpha)
	local spans = {}
	for _, segment in ipairs(segments) do
		spans[#spans + 1] = string.format('<tspan %s>%s</tspan>', Fill(segment[2], alpha), Escape(segment[1]))
	end
	return spans
end

function Context:DrawInlineText(chunks, rect, y, justify, style, alpha)
	local size = style.size
	local total = 0
	for _, chunk in ipairs(chunks) do
		if chunk.icon then
			local width, height = self:IconSize(chunk.icon, size)
			chunk.width, chunk.height = width, height
			chunk.advance = width + math.max(chunk.icon.x, 0)
		else
			chunk.advance = 0
			for _, segment in ipairs(chunk.segments) do chunk.advance = chunk.advance + TextWidth(segment[1], size) end
		end
		total = total + chunk.advance
	end
	local cursor = rect.left
	if justify == "CENTER" then cursor = rect.left + (rect.width - total) / 2 elseif justify == "RIGHT" then cursor = rect.left + rect.width - total end
	for _, chunk in ipairs(chunks) do
		if chunk.icon then
			local target = { left = cursor + chunk.icon.x, top = y - chunk.height / 2 - chunk.icon.y, width = chunk.width, height = chunk.height }
			self:PaintTexture(chunk.icon.texture, target, alpha)
		elseif chunk.advance > 0 then
			self:Emit(self:TextMarkup(cursor, y, style, "start", Spans(chunk.segments, alpha),
				string.format(' textLength="%s" lengthAdjust="spacing"', Number(chunk.advance))))
		end
		cursor = cursor + chunk.advance
	end
end

function Context:DrawText(region, rect, alpha, text)
	text = text or self.adapter.Text(region)
	if not text or text.text == nil or tostring(text.text) == "" then return end
	local size = text.size or 12
	local justify = text.justifyH or "CENTER"
	local y = rect.top + rect.height / 2
	if text.justifyV == "TOP" then y = rect.top + size / 2 elseif text.justifyV == "BOTTOM" then y = rect.top + rect.height - size / 2 end
	local flags = text.flags or ""
	local stroke = ""
	if flags:find("OUTLINE", 1, true) then
		stroke = string.format(' stroke="#000" stroke-width="%s" stroke-linejoin="round" paint-order="stroke"',
			Number(flags:find("THICK", 1, true) and size * 0.2 or size * 0.12))
	end
	local family, weight = self.font(text.font)
	local style = { family = family, weight = weight, size = size, stroke = stroke }
	local segments = Segments(tostring(text.text), text.color or DEFAULT_TEXT_COLOR)
	local chunks = Chunks(segments)
	local hasIcon = false
	for _, chunk in ipairs(chunks) do hasIcon = hasIcon or chunk.icon ~= nil end
	if hasIcon then
		self:DrawInlineText(chunks, rect, y, justify, style, alpha)
		return
	end
	local x = rect.left
	if justify == "CENTER" then x = rect.left + rect.width / 2 elseif justify == "RIGHT" then x = rect.left + rect.width end
	self:Emit(self:TextMarkup(x, y, style, ANCHORS[justify] or "middle", Spans(segments, alpha)))
end

function Context:Finish(view, width, height, background)
	local out = {
		string.format('<svg xmlns="http://www.w3.org/2000/svg" width="%d" height="%d" viewBox="%s %s %s %s">',
			width, height, Number(view.left), Number(view.top), Number(width), Number(height)),
	}
	if #self.defs > 0 then out[#out + 1] = "<defs>" .. table.concat(self.defs) .. "</defs>" end
	out[#out + 1] = string.format('<rect x="%s" y="%s" width="%d" height="%d" fill="%s"/>',
		Number(view.left), Number(view.top), width, height, background)
	for _, markup in ipairs(self.body) do out[#out + 1] = markup end
	out[#out + 1] = "</svg>\n"
	return table.concat(out, "\n")
end

-- The four edges of `rect` as rects `thickness` wide.
local function Edges(rect, thickness)
	return {
		{ left = rect.left, top = rect.top, width = rect.width, height = thickness },
		{ left = rect.left, top = rect.top + rect.height - thickness, width = rect.width, height = thickness },
		{ left = rect.left, top = rect.top, width = thickness, height = rect.height },
		{ left = rect.left + rect.width - thickness, top = rect.top, width = thickness, height = rect.height },
	}
end

local DEBUG_BORDER, DEBUG_ANCHOR = { 1, 0, 0, 0.8 }, { 0, 1, 0, 1 }

-- Debug overlay, drawn with the backend's FillRect: a red border around the
-- region and a green dot on each of its own anchor points (TOPLEFT and
-- BOTTOMRIGHT for SetAllPoints).
function Context:DrawDebug(region, rect)
	for _, edge in ipairs(Edges(rect, 0.5)) do self:FillRect(edge, DEBUG_BORDER, 1) end
	for _, point in ipairs(self.adapter.Points(region)) do
		for _, name in ipairs(point.all and { "TOPLEFT", "BOTTOMRIGHT" } or { point.point }) do
			local fraction = Layout.FRACTIONS[name]
			local x, y = rect.left + fraction[1] * rect.width, rect.top + fraction[2] * rect.height
			self:FillRect({ left = x - 1.5, top = y - 1.5, width = 3, height = 3 }, DEBUG_ANCHOR, 1)
		end
	end
end

function Paint.Render(options)
	local adapter, layout, root = options.adapter, options.layout, options.root
	local context = setmetatable({
		scale = options.scale or 1,
		adapter = adapter,
		layout = layout,
		root = root,
		image = options.image or function() return nil end,
		atlas = options.atlas or function() return nil end,
		font = options.font or function() return nil end,
		fontFile = options.fontFile or function() return nil end,
		model = options.model or function() return nil end,
		file = options.file or function() return nil end,
		defs = {},
		body = {},
		images = {},
		clips = {},
		clipIds = {},
		nextId = 0,
	}, options.context or Context)
	local rootRect = layout:Rect(root)
	if not rootRect then error("wowproof: the region has no resolvable position", 2) end
	if not adapter.Shown(root) then error("wowproof: the region is hidden", 2) end

	local entries, bounds = {}, nil
	for _, region in ipairs(context:Collect(root, {})) do
		local rect = layout:Rect(region)
		local clip = rect and context:Clip(region)
		local shown = rect and (clip and Intersect(rect, clip) or (not clip and rect))
		if shown and shown.width > 0 and shown.height > 0 and context:Visible(region) and context:Lit(region) then
			local alpha = context:EffectiveAlpha(region)
			if alpha > 0 then
				entries[#entries + 1] = { region = region, rect = rect, clip = clip, alpha = alpha, key = context:SortKey(region) }
				if Scene.IsRegion(adapter, region) or not adapter.FillOf then bounds = Union(bounds, shown) end
			end
		end
	end
	table.sort(entries, CompareKeys)

	for _, entry in ipairs(entries) do
		local clipped = entry.clip and not Contains(entry.clip, entry.rect)
		if clipped then context:PushClip(entry.clip) end
		local kind = adapter.Type(entry.region)
		if kind == "Texture" then
			context:DrawTexture(entry.region, context:Snap(entry.region, entry.rect), entry.alpha)
		elseif kind == "Line" then
			context:DrawTexture(entry.region, entry.rect, entry.alpha)
		elseif kind == "FontString" then
			context:DrawText(entry.region, entry.rect, entry.alpha)
		elseif kind == "EditBox" then
			context:DrawEditBox(entry.region, entry.rect, entry.alpha)
		elseif Scene.IsModel(adapter, entry.region) then
			context:DrawModel(entry.region, entry.rect, entry.alpha)
		elseif kind == "Cooldown" then
			context:DrawCooldown(entry.region, entry.rect, entry.alpha)
		elseif adapter.Minimap and adapter.Minimap(entry.region) then
			context:DrawMinimap(adapter.Minimap(entry.region), entry.rect, entry.alpha)
		elseif not adapter.FillOf and not Scene.IsRegion(adapter, entry.region) then
			context:DrawBar(entry.region, entry.alpha)
		end
		if clipped then context:PopClip() end
	end
	if options.debug then
		for _, entry in ipairs(entries) do context:DrawDebug(entry.region, entry.rect) end
	end

	local pad = options.pad or 8
	local view = Intersect(Union(bounds or rootRect, rootRect), layout.screen) or rootRect
	-- The view starts on a device pixel, so snapped edges fall between pixels.
	local left, top = context:PixelFloor(view.left - pad), context:PixelFloor(view.top - pad)
	view = { left = left, top = top, width = view.left + view.width + pad - left, height = view.top + view.height + pad - top }
	local width, height = math.ceil(view.width), math.ceil(view.height)
	return context:Finish(view, width, height, options.background or "#14171c"),
		{ width = width, height = height, left = view.left, top = view.top, regions = #entries }
end

Paint.Context = Context
Paint.Chunks = Chunks
Paint.Multiply = Multiply
Paint.Clamp = Clamp
Paint.Intersect = Intersect
Paint.Edges = Edges
Paint.DEFAULT_TEXT_COLOR = DEFAULT_TEXT_COLOR
Paint.PLACEHOLDER_COLOR = PLACEHOLDER_COLOR
Paint.MINIMAP_COLOR = MINIMAP_COLOR

return Paint
