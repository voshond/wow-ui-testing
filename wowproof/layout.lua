local Layout = {}
Layout.__index = Layout

local FRACTIONS = {
	TOPLEFT = { 0, 0 },
	TOP = { 0.5, 0 },
	TOPRIGHT = { 1, 0 },
	LEFT = { 0, 0.5 },
	CENTER = { 0.5, 0.5 },
	RIGHT = { 1, 0.5 },
	BOTTOMLEFT = { 0, 1 },
	BOTTOM = { 0.5, 1 },
	BOTTOMRIGHT = { 1, 1 },
}
Layout.FRACTIONS = FRACTIONS

local UNRESOLVED = false

-- options.measure(region, text, effectiveScale, width) -> width, height in the
-- region's own units: the text measurer (wowproof.text) for intrinsic sizes.
function Layout.New(adapter, screen, options)
	screen = screen or { width = 1920, height = 1080 }
	return setmetatable({
		adapter = adapter,
		measure = options and options.measure,
		screen = { left = 0, top = 0, width = screen.width, height = screen.height },
		rects = {},
		drawn = {},
		scales = {},
		resolving = {},
	}, Layout)
end

function Layout:Scale(region)
	local cached = self.scales[region]
	if cached then return cached end
	local scale = self.adapter.Scale(region) or 1
	local ignores = self.adapter.IgnoresParentScale and self.adapter.IgnoresParentScale(region)
	local parent = not ignores and self.adapter.Parent(region)
	if parent then scale = scale * self:Scale(parent) end
	self.scales[region] = scale
	return scale
end

function Layout:Place(region, rect)
	self.rects[region] = rect
end

-- Where the anchors put a region, without what animations draw: the geometry
-- the client reports (GetRect) and that other regions anchor to.
function Layout:StaticRect(region)
	if region == nil then return self.screen end
	local cached = self.rects[region]
	if cached ~= nil then return cached or nil end
	if self.resolving[region] then return nil end
	self.resolving[region] = true
	local rect = self:Resolve(region)
	self.resolving[region] = nil
	self.rects[region] = rect or UNRESOLVED
	return rect
end

-- One animation transform (adapter.Transform) of `node` applied to `rect`:
-- scale around the origin point of the node's static rect, then translation,
-- both in the node's units.
function Layout:Transform(node, transform, rect)
	local base = self:StaticRect(node)
	if not base then return rect end
	local scale = self:Scale(node)
	local origin = transform.origin or { "CENTER", 0, 0 }
	local fraction = FRACTIONS[origin[1]] or FRACTIONS.CENTER
	local ox = base.left + fraction[1] * base.width + (origin[2] or 0) * scale
	local oy = base.top + fraction[2] * base.height - (origin[3] or 0) * scale
	local sx, sy = transform.scaleX or 1, transform.scaleY or 1
	return {
		left = ox + (rect.left - ox) * sx + (transform.x or 0) * scale,
		top = oy + (rect.top - oy) * sy - (transform.y or 0) * scale,
		width = rect.width * sx,
		height = rect.height * sy,
	}
end

-- A Rotation animation playing on the region itself: its angle in radians
-- (counterclockwise) and the point it turns around, the origin point of its
-- drawn rect; nil when it doesn't turn. Its rect stays unturned.
function Layout:Rotation(region)
	local transform = self.adapter.Transform and self.adapter.Transform(region)
	local radians = transform and transform.rotation
	local rect = radians and radians ~= 0 and self:Rect(region)
	if not rect then return nil end
	local origin = transform.rotationOrigin or { "CENTER", 0, 0 }
	local fraction = FRACTIONS[origin[1]] or FRACTIONS.CENTER
	local scale = self:Scale(region)
	return radians, rect.left + fraction[1] * rect.width + (origin[2] or 0) * scale,
		rect.top + fraction[2] * rect.height - (origin[3] or 0) * scale
end

-- Where a region draws: its static rect moved by the animations playing on
-- it and on its parents, like the client's render transforms. Regions anchored
-- to an animated region that is not their parent stay put.
function Layout:Rect(region)
	if region == nil then return self.screen end
	local cached = self.drawn[region]
	if cached ~= nil then return cached or nil end
	local rect = self:StaticRect(region)
	local node = rect and self.adapter.Transform and region
	while node do
		local transform = self.adapter.Transform(node)
		if transform then rect = self:Transform(node, transform, rect) end
		node = self.adapter.Parent(node)
	end
	self.drawn[region] = rect or UNRESOLVED
	return rect
end

-- Like the client, per axis an edge anchor (TOP, LEFT, ...) wins over the
-- centre component of another anchor: LEFT + RIGHT + TOP with a height puts
-- the region below TOP, not around the vertical centre LEFT names.
local function Axis(anchors, size)
	local edges = {}
	for _, anchor in ipairs(anchors) do
		if anchor[1] ~= 0.5 then edges[#edges + 1] = anchor end
	end
	if #edges > 0 then anchors = edges end
	local low, high
	for _, anchor in ipairs(anchors) do
		if not low or anchor[1] < low[1] then low = anchor end
		if not high or anchor[1] > high[1] then high = anchor end
	end
	if not low then return nil end
	if low[1] ~= high[1] then
		local span = (high[2] - low[2]) / (high[1] - low[1])
		return low[2] - low[1] * span, span
	end
	return low[2] - low[1] * size, size
end

function Layout:IntrinsicSize(region, width, height)
	if self.adapter.Type(region) ~= "FontString" then return width, height end
	if width ~= 0 and height ~= 0 then return width, height end
	local text = self.adapter.Text(region)
	local size = text and text.size or 12
	local measuredWidth, measuredHeight
	if self.measure and text and text.text ~= nil then
		-- A set width wraps the text, and the height follows the lines.
		measuredWidth, measuredHeight = self.measure(region, text, self:Scale(region), width)
	end
	-- Without the measurer (no LuaJIT or no font file): a rough per-character guess.
	if width == 0 then width = measuredWidth or #tostring(text and text.text or "") * size * 0.55 end
	if height == 0 then height = measuredHeight or size end
	return width, height
end

local function Clamp(value)
	if value < 0 then return 0 end
	if value > 1 then return 1 end
	return value
end

-- Like the client, an empty range (min == max) shows a full bar, except
-- with the STANDARD_NO_RANGE_FILL fill style.
local function FillFraction(info)
	local low, high, value = info.min or 0, info.max or 1, info.value or 0
	if high > low then return Clamp((value - low) / (high - low)) end
	return info.fillStyle == "STANDARD_NO_RANGE_FILL" and 0 or 1
end

-- The part of the bar the fill covers along its fill axis, as fractions from
-- the bar's start (left edge, or bottom edge for vertical bars).
local function FillSpan(info)
	local fraction = FillFraction(info)
	if info.fillStyle == "CENTER" then return 0.5 - fraction / 2, 0.5 + fraction / 2 end
	if info.reverse or info.fillStyle == "REVERSE" then return 1 - fraction, 1 end
	return 0, fraction
end

-- The fill's rect, and its texture coordinates in the fill texture's own UV
-- space (8 values, SetTexCoord corner order): the client shrinks the fill
-- and crops its texture by the same fraction, so a bar at 35% shows the first
-- 35% of the texture. A vertical bar with rotatesTexture runs the texture's
-- U axis from bottom to top. static: from the bar's static rect, as the
-- layout places the fill before animations move it.
function Layout:FillRect(bar, static)
	local rect
	if static then rect = self:StaticRect(bar) else rect = self:Rect(bar) end
	local info = rect and self.adapter.Bar(bar)
	if not info then return nil end
	local from, to = FillSpan(info)
	local fill = { left = rect.left, top = rect.top, width = rect.width, height = rect.height }
	local coords
	if info.orientation == "VERTICAL" then
		fill.top = rect.top + rect.height * (1 - to)
		fill.height = rect.height * (to - from)
		if info.rotatesTexture then
			coords = { to, 0, from, 0, to, 1, from, 1 }
		else
			coords = { 0, 1 - to, 0, 1 - from, 1, 1 - to, 1, 1 - from }
		end
	else
		fill.left = rect.left + rect.width * from
		fill.width = rect.width * (to - from)
		coords = { from, 0, from, 1, to, 0, to, 1 }
	end
	return fill, coords
end

-- A line's ends in screen units, { x1, y1, x2, y2, thickness }, or nil while
-- either end is unset or unresolved. Each end is a point on its relative
-- region plus the offset, like SetPoint.
function Layout:LineEnds(region)
	local line = self.adapter.Line and self.adapter.Line(region)
	if not line or not line.startPoint or not line.endPoint then return nil end
	local scale = self:Scale(region)
	local ends = { thickness = (line.thickness or 1) * scale }
	for index, anchor in ipairs({ line.startPoint, line.endPoint }) do
		local target = self:Rect(anchor.relativeTo or self.adapter.Parent(region))
		local fraction = FRACTIONS[anchor.point]
		if not target then return nil end
		if not fraction then error("unknown anchor point " .. tostring(anchor.point), 2) end
		ends[index * 2 - 1] = target.left + fraction[1] * target.width + (anchor.x or 0) * scale
		ends[index * 2] = target.top + fraction[2] * target.height - (anchor.y or 0) * scale
	end
	return ends
end

-- Like the client, a slider's thumb sits at the value's share of the range,
-- inside the slider: from the left of a horizontal slider, from the top of a
-- vertical one, centred across. A thumb without a size is square across.
function Layout:ThumbRect(slider, thumb)
	local rect = self:StaticRect(slider)
	local info = rect and self.adapter.Slider(slider)
	if not info then return nil end
	local scale = self:Scale(thumb)
	local width, height = self.adapter.Size(thumb)
	width, height = (width or 0) * scale, (height or 0) * scale
	local vertical = info.orientation == "VERTICAL"
	local across = vertical and rect.width or rect.height
	if width == 0 then width = across end
	if height == 0 then height = across end
	local share = info.max > info.min and Clamp((info.value - info.min) / (info.max - info.min)) or 0
	if vertical then
		return { left = rect.left + (rect.width - width) / 2, top = rect.top + (rect.height - height) * share, width = width, height = height }
	end
	return { left = rect.left + (rect.width - width) * share, top = rect.top + (rect.height - height) / 2, width = width, height = height }
end

function Layout:Resolve(region)
	local adapter = self.adapter
	local bar = adapter.FillOf and adapter.FillOf(region)
	if bar then return (self:FillRect(bar, true)) end
	local slider = adapter.ThumbOf and adapter.ThumbOf(region)
	if slider then return self:ThumbRect(slider, region) end
	if adapter.Type(region) == "Line" then
		-- A line's rect holds the line and its thickness.
		local ends = self:LineEnds(region)
		if not ends then return nil end
		local half = ends.thickness / 2
		local left, top = math.min(ends[1], ends[3]) - half, math.min(ends[2], ends[4]) - half
		return { left = left, top = top, width = math.abs(ends[3] - ends[1]) + half * 2, height = math.abs(ends[4] - ends[2]) + half * 2 }
	end
	local points = adapter.Points(region)
	local parent = adapter.Parent(region)
	if #points == 0 then
		if parent then return nil end
		return self.screen
	end
	local scale = self:Scale(region)
	local width, height = adapter.Size(region)
	width, height = self:IntrinsicSize(region, width or 0, height or 0)
	width, height = width * scale, height * scale
	local xs, ys = {}, {}
	for _, point in ipairs(points) do
		local relative = point.relativeTo or parent
		local target = self:StaticRect(relative)
		if not target then return nil end
		if point.all then
			xs[#xs + 1] = { 0, target.left }
			xs[#xs + 1] = { 1, target.left + target.width }
			ys[#ys + 1] = { 0, target.top }
			ys[#ys + 1] = { 1, target.top + target.height }
		else
			local own = FRACTIONS[point.point]
			local other = FRACTIONS[point.relativePoint or point.point]
			if not own or not other then
				error("unknown anchor point " .. tostring(point.point) .. "/" .. tostring(point.relativePoint), 2)
			end
			xs[#xs + 1] = { own[1], target.left + other[1] * target.width + (point.x or 0) * scale }
			ys[#ys + 1] = { own[2], target.top + other[2] * target.height - (point.y or 0) * scale }
		end
	end
	local left, resolvedWidth = Axis(xs, width)
	local top, resolvedHeight = Axis(ys, height)
	return { left = left, top = top, width = resolvedWidth, height = resolvedHeight }
end

return Layout
