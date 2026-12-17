-- Software rasteriser for wowproof.quads scenes (LuaJIT ffi). It blends in
-- sRGB like the client: BLEND is source over, ADD adds, MOD multiplies,
-- ALPHAKEY draws opaque where alpha passes its threshold and DISABLE draws
-- opaque everywhere. A quad's masks multiply its alpha per pixel, and its
-- desaturation greys its colour by luma before it blends. Axis-aligned quads cover pixels
-- exactly; other convex quads and triangles cover them by their edges'
-- distance to the pixel centre.
local ffi = require("ffi")
local Raster = require("wowproof.raster")

local floor, max, min = math.floor, math.max, math.min

-- About 0.8 by WoWProgramming's SetBlendMode page; not measured in a client.
local ALPHAKEY_THRESHOLD = 0.8

local Rasterize = {}

local images = {}

-- An image file as { width, height, rgba = uint8[] }, through ImageMagick.
local function Image(png)
	local cached = images[png]
	if cached ~= nil then return cached or nil end
	local width, height = Raster.PngSize(png)
	local tool = Raster.ImageTool()
	local pipe = width and tool and io.popen(string.format("%s %s -depth 8 rgba:- 2>/dev/null", tool, Raster.Quote(png)))
	local data = pipe and pipe:read("*a")
	if pipe then pipe:close() end
	if not data or #data ~= width * height * 4 then
		images[png] = false
		return nil
	end
	local rgba = ffi.new("uint8_t[?]", #data)
	ffi.copy(rgba, data, #data)
	cached = { width = width, height = height, rgba = rgba }
	images[png] = cached
	return cached
end
Rasterize.Image = Image

local function Wrap(value, size)
	value = value % size
	if value < 0 then value = value + size end
	return value
end

local function Texel(image, x, y, wrap)
	local width, height = image.width, image.height
	if wrap then
		x, y = Wrap(x, width), Wrap(y, height)
	else
		x, y = min(max(x, 0), width - 1), min(max(y, 0), height - 1)
	end
	local offset = (y * width + x) * 4
	local rgba = image.rgba
	return rgba[offset], rgba[offset + 1], rgba[offset + 2], rgba[offset + 3]
end

-- Bilinear sample at texture coordinate (u, v); returns 0-1 channels.
local function Sample(image, u, v, wrap)
	local x, y = u * image.width - 0.5, v * image.height - 0.5
	local x0, y0 = floor(x), floor(y)
	local fx, fy = x - x0, y - y0
	local r00, g00, b00, a00 = Texel(image, x0, y0, wrap)
	local r10, g10, b10, a10 = Texel(image, x0 + 1, y0, wrap)
	local r01, g01, b01, a01 = Texel(image, x0, y0 + 1, wrap)
	local r11, g11, b11, a11 = Texel(image, x0 + 1, y0 + 1, wrap)
	local w00, w10, w01, w11 = (1 - fx) * (1 - fy), fx * (1 - fy), (1 - fx) * fy, fx * fy
	-- Weight colour by alpha so transparent texels don't bleed their colour.
	local a = a00 * w00 + a10 * w10 + a01 * w01 + a11 * w11
	if a <= 0 then return 0, 0, 0, 0 end
	local r = (r00 * a00 * w00 + r10 * a10 * w10 + r01 * a01 * w01 + r11 * a11 * w11) / a
	local g = (g00 * a00 * w00 + g10 * a10 * w10 + g01 * a01 * w01 + g11 * a11 * w11) / a
	local b = (b00 * a00 * w00 + b10 * a10 * w10 + b01 * a01 * w01 + b11 * a11 * w11) / a
	return r / 255, g / 255, b / 255, a / 255
end

local function Lerp4(values, s, t, index)
	-- values are corners UL, LL, UR, LR; s runs left to right, t top to bottom.
	local ul, ll, ur, lr = values[1][index], values[2][index], values[3][index], values[4][index]
	return (ul * (1 - s) + ur * s) * (1 - t) + (ll * (1 - s) + lr * s) * t
end

local function Overlap(low, high, pixel)
	return max(0, min(high, pixel + 1) - max(low, pixel))
end

local function UVCorners(uv)
	return { { uv[1], uv[2] }, { uv[3], uv[4] }, { uv[5], uv[6] }, { uv[7], uv[8] } }
end

-- Masks: each multiplies a quad's alpha by its own alpha at every pixel,
-- sampled over the mask's rect.

-- Whether a wrap mode hides everything outside the mask's rect.
local function Hides(wrap)
	return type(wrap) == "string" and wrap:upper():find("^CLAMPTOBLACK") ~= nil
end

-- A position in the mask's rect (0 to 1) past its edge: REPEAT wraps it, any
-- other mode clamps it. CLAMPTOBLACK masks hide those pixels through the
-- quad's bounds instead, so their edge pixels keep their coverage.
local function Edge(value, wrap)
	if wrap == true or (type(wrap) == "string" and wrap:upper() == "REPEAT") then return value % 1 end
	return min(max(value, 0), 1)
end

-- Coverage of the ellipse inscribed in texture space, anti-aliased over one
-- device pixel; spanX and spanY are device pixels per unit of u and v.
local function Ellipse(u, v, spanX, spanY)
	local rx, ry = spanX / 2, spanY / 2
	local x, y = (u - 0.5) * spanX, (v - 0.5) * spanY
	local gx, gy = 2 * x / (rx * rx), 2 * y / (ry * ry)
	local gradient = math.sqrt(gx * gx + gy * gy)
	if gradient <= 0 then return 1 end
	local distance = (x * x / (rx * rx) + y * y / (ry * ry) - 1) / gradient
	return min(max(0.5 - distance, 0), 1)
end

-- A quad's masks in device pixels, with their images loaded.
local function PixelMasks(masks, X, Y, scale)
	local out = {}
	for index, mask in ipairs(masks) do
		local rect, uv = mask.rect, UVCorners(mask.uv)
		local width, height = rect.width * scale, rect.height * scale
		out[index] = {
			x0 = X(rect.left), y0 = Y(rect.top), width = width, height = height,
			image = type(mask.image) == "string" and Image(mask.image) or nil,
			uv = uv,
			shape = mask.shape,
			alpha = mask.alpha or 1,
			spanX = width / max(math.abs(uv[3][1] - uv[1][1]), 1e-9),
			spanY = height / max(math.abs(uv[2][2] - uv[1][2]), 1e-9),
			wrapH = mask.wrapH, wrapV = mask.wrapV,
			hidesH = Hides(mask.wrapH), hidesV = Hides(mask.wrapV),
		}
	end
	return out
end

local function MaskAlpha(mask, px, py)
	if mask.width <= 0 or mask.height <= 0 then return 0 end
	local s = Edge((px + 0.5 - mask.x0) / mask.width, mask.wrapH)
	local t = Edge((py + 0.5 - mask.y0) / mask.height, mask.wrapV)
	local u, v = Lerp4(mask.uv, s, t, 1), Lerp4(mask.uv, s, t, 2)
	if mask.image then
		local _, _, _, alpha = Sample(mask.image, u, v, false)
		return mask.alpha * alpha
	elseif mask.shape == "ellipse" then
		return mask.alpha * Ellipse(u, v, mask.spanX, mask.spanY)
	end
	return mask.alpha
end

local function Lerp3(values, w1, w2, w3, index)
	return values[1][index] * w1 + values[2][index] * w2 + values[3][index] * w3
end

-- Shading: a quad's colour at a pixel (alpha already times its masks)
-- through its desaturation, blend mode and the pixel's coverage onto the canvas.
local function Shade(pixels, offset, quad, r, g, b, a, coverage)
	local desaturation = quad.desaturation or 0
	if desaturation > 0 then
		local gray = r * 0.299 + g * 0.587 + b * 0.114
		r, g, b = r + (gray - r) * desaturation, g + (gray - g) * desaturation, b + (gray - b) * desaturation
	end
	local blend = quad.blend or "BLEND"
	if blend == "ALPHAKEY" then
		a = a > ALPHAKEY_THRESHOLD and 1 or 0
	elseif blend == "DISABLE" then
		a = 1
	end
	a = a * coverage
	if a <= 0 then return end
	if blend == "ADD" then
		pixels[offset] = min(1, pixels[offset] + r * a)
		pixels[offset + 1] = min(1, pixels[offset + 1] + g * a)
		pixels[offset + 2] = min(1, pixels[offset + 2] + b * a)
	elseif blend == "MOD" then
		pixels[offset] = pixels[offset] * (1 - a + r * a)
		pixels[offset + 1] = pixels[offset + 1] * (1 - a + g * a)
		pixels[offset + 2] = pixels[offset + 2] * (1 - a + b * a)
	else
		pixels[offset] = pixels[offset] * (1 - a) + r * a
		pixels[offset + 1] = pixels[offset + 1] * (1 - a) + g * a
		pixels[offset + 2] = pixels[offset + 2] * (1 - a) + b * a
	end
end

-- The vertex colour times the texture at (u, v).
local function Fragment(image, wrap, u, v, cr, cg, cb, ca)
	if not image then return cr, cg, cb, ca end
	local tr, tg, tb, ta = Sample(image, u, v, wrap)
	return tr * cr, tg * cg, tb * cb, ta * ca
end

-- Coverage, masks and shading of one pixel.
local function Plot(job, px, py, coverage, r, g, b, a)
	if job.masks then
		for _, mask in ipairs(job.masks) do
			if a <= 0 then break end
			a = a * MaskAlpha(mask, px, py)
		end
	end
	Shade(job.pixels, (py * job.width + px) * 3, job.quad, r, g, b, a, coverage)
end

-- Axis-aligned quads (and glyphs): exact pixel overlap, s and t linear.
local function PaintRect(job, x0, y0, x1, y1)
	local quad, image = job.quad, job.image
	local glyph = quad.glyph
	if glyph then
		x0, y0 = floor(x0 + 0.5), floor(y0 + 0.5)
		x1, y1 = x0 + image.width, y0 + image.height
	end
	local cx0, cy0 = max(job.x0, x0), max(job.y0, y0)
	local cx1, cy1 = min(job.x1, x1), min(job.y1, y1)
	if cx1 <= cx0 or cy1 <= cy0 then return end
	local width, height = x1 - x0, y1 - y0
	local colors, uvCorners = quad.colors, UVCorners(quad.uv)
	local flat = colors[1] == colors[2] and colors[1] == colors[3] and colors[1] == colors[4]
	for py = max(0, floor(cy0)), min(job.height - 1, floor(cy1 - 1e-9)) do
		local coverY = Overlap(cy0, cy1, py)
		local t = (py + 0.5 - y0) / height
		for px = max(0, floor(cx0)), min(job.width - 1, floor(cx1 - 1e-9)) do
			local s = (px + 0.5 - x0) / width
			local cr, cg, cb, ca
			if flat then
				local color = colors[1]
				cr, cg, cb, ca = color[1], color[2], color[3], color[4]
			else
				cr, cg, cb, ca = Lerp4(colors, s, t, 1), Lerp4(colors, s, t, 2), Lerp4(colors, s, t, 3), Lerp4(colors, s, t, 4)
			end
			local r, g, b, a
			if glyph then
				r, g, b, a = cr, cg, cb, ca * image.alpha[(py - y0) * image.width + (px - x0)] / 255
			else
				r, g, b, a = Fragment(image, quad.wrap, Lerp4(uvCorners, s, t, 1), Lerp4(uvCorners, s, t, 2), cr, cg, cb, ca)
			end
			Plot(job, px, py, coverY * Overlap(cx0, cx1, px), r, g, b, a)
		end
	end
end

-- The edges of a convex polygon (a ring of device points), each with the
-- scale that turns its cross product into a signed distance, positive
-- inside; nil for a polygon without area. modes[i] is edge i's: "soft"
-- (anti-aliased, the default) or, for edges a neighbour shares, "open" or
-- "closed" (a hard edge that leaves out or keeps pixel centres on it), so
-- shared edges cover each pixel once.
local function PolygonEdges(ring, modes)
	local area = 0
	for index, p in ipairs(ring) do
		local q = ring[index % #ring + 1]
		area = area + p[1] * q[2] - q[1] * p[2]
	end
	if math.abs(area) < 1e-12 then return nil end
	local edges = {}
	for index, p in ipairs(ring) do
		local q = ring[index % #ring + 1]
		local dx, dy = q[1] - p[1], q[2] - p[2]
		local length = math.sqrt(dx * dx + dy * dy)
		edges[index] = {
			x = p[1], y = p[2], dx = dx, dy = dy,
			scale = length > 0 and (area > 0 and 1 or -1) / length or nil,
			mode = modes and modes[index] or "soft",
		}
	end
	return edges
end

local function EdgeCoverage(edge, x, y)
	if not edge.scale then return 1 end
	local distance = (edge.dx * (y - edge.y) - edge.dy * (x - edge.x)) * edge.scale
	if edge.mode == "open" then return distance > 0 and 1 or 0 end
	if edge.mode == "closed" then return distance >= 0 and 1 or 0 end
	return min(max(0.5 + distance, 0), 1)
end

-- (s, t) of point (x, y) in the bilinear quad with corners UL, LL, UR, LR.
local function InverseBilinear(corners, x, y)
	local a, d, b, c = corners[1], corners[2], corners[3], corners[4]
	local ex, ey = b[1] - a[1], b[2] - a[2]
	local fx, fy = d[1] - a[1], d[2] - a[2]
	local gx, gy = a[1] - b[1] + c[1] - d[1], a[2] - b[2] + c[2] - d[2]
	local hx, hy = x - a[1], y - a[2]
	local k2 = gx * fy - gy * fx
	local k1 = ex * fy - ey * fx + hx * gy - hy * gx
	local k0 = hx * ey - hy * ex
	local function S(t)
		local sx, sy = ex + gx * t, ey + gy * t
		if math.abs(sx) >= math.abs(sy) then return (hx - fx * t) / sx end
		return (hy - fy * t) / sy
	end
	if math.abs(k2) < 1e-9 then
		local t = -k0 / k1
		return S(t), t
	end
	local root = math.sqrt(max(k1 * k1 - 4 * k0 * k2, 0))
	local t = (-k1 - root) / (2 * k2)
	local s = S(t)
	if s < -0.5 or s > 1.5 or t < -0.5 or t > 1.5 then
		t = (-k1 + root) / (2 * k2)
		s = S(t)
	end
	return s, t
end

-- Any convex quad (corners UL, LL, UR, LR) or triangle: coverage from its
-- edges, s and t (or barycentric weights) from the pixel centre.
local function PaintPolygon(job, corners)
	local quad, image = job.quad, job.image
	local triangle = #corners == 3
	local ring = triangle and corners or { corners[1], corners[3], corners[4], corners[2] }
	local edges = PolygonEdges(ring, quad.edges)
	if not edges then return end
	local bx0, by0, bx1, by1 = math.huge, math.huge, -math.huge, -math.huge
	for _, p in ipairs(ring) do
		bx0, by0, bx1, by1 = min(bx0, p[1]), min(by0, p[2]), max(bx1, p[1]), max(by1, p[2])
	end
	local cx0, cy0 = max(job.x0, bx0 - 0.5), max(job.y0, by0 - 0.5)
	local cx1, cy1 = min(job.x1, bx1 + 0.5), min(job.y1, by1 + 0.5)
	if cx1 <= cx0 or cy1 <= cy0 then return end
	local colors, uvCorners = quad.colors, UVCorners(quad.uv)
	local p1, p2, p3 = corners[1], corners[2], corners[3]
	local area = (p2[1] - p1[1]) * (p3[2] - p1[2]) - (p3[1] - p1[1]) * (p2[2] - p1[2])
	for py = max(0, floor(cy0)), min(job.height - 1, floor(cy1 - 1e-9)) do
		local y = py + 0.5
		for px = max(0, floor(cx0)), min(job.width - 1, floor(cx1 - 1e-9)) do
			local x = px + 0.5
			local coverage = Overlap(job.x0, job.x1, px) * Overlap(job.y0, job.y1, py)
			if triangle then
				coverage = coverage * EdgeCoverage(edges[1], x, y) * EdgeCoverage(edges[2], x, y) * EdgeCoverage(edges[3], x, y)
			else
				coverage = coverage * max(0, EdgeCoverage(edges[1], x, y) + EdgeCoverage(edges[3], x, y) - 1)
					* max(0, EdgeCoverage(edges[2], x, y) + EdgeCoverage(edges[4], x, y) - 1)
			end
			if coverage > 0 then
				local u, v, cr, cg, cb, ca
				if triangle then
					local w2 = ((x - p1[1]) * (p3[2] - p1[2]) - (p3[1] - p1[1]) * (y - p1[2])) / area
					local w3 = ((p2[1] - p1[1]) * (y - p1[2]) - (x - p1[1]) * (p2[2] - p1[2])) / area
					local w1 = 1 - w2 - w3
					u, v = Lerp3(uvCorners, w1, w2, w3, 1), Lerp3(uvCorners, w1, w2, w3, 2)
					cr, cg, cb, ca = Lerp3(colors, w1, w2, w3, 1), Lerp3(colors, w1, w2, w3, 2), Lerp3(colors, w1, w2, w3, 3), Lerp3(colors, w1, w2, w3, 4)
				else
					local s, t = InverseBilinear(corners, x, y)
					s, t = min(max(s, 0), 1), min(max(t, 0), 1)
					u, v = Lerp4(uvCorners, s, t, 1), Lerp4(uvCorners, s, t, 2)
					cr, cg, cb, ca = Lerp4(colors, s, t, 1), Lerp4(colors, s, t, 2), Lerp4(colors, s, t, 3), Lerp4(colors, s, t, 4)
				end
				Plot(job, px, py, coverage, Fragment(image, quad.wrap, u, v, cr, cg, cb, ca))
			end
		end
	end
end

-- Whether quad corners (UL, LL, UR, LR) span an axis-aligned rectangle.
local function IsRect(pos)
	return #pos == 8 and pos[1] == pos[3] and pos[5] == pos[7] and pos[2] == pos[6] and pos[4] == pos[8]
		and pos[1] < pos[5] and pos[2] < pos[4]
end

-- Paints a quad: 4 corners (UL, LL, UR, LR), or 3 for a triangle.
local function Paint(canvas, quad, view, scale)
	local function X(value) return (value - view.left) * scale end
	local function Y(value) return (value - view.top) * scale end
	local image = quad.image
	if not quad.glyph and type(image) == "string" then
		image = Image(image)
		if not image then return end
	end
	-- What the quad may draw on: its clip rect, narrowed by masks that hide
	-- everything outside their own rect.
	local job = {
		pixels = canvas.pixels, width = canvas.width, height = canvas.height, quad = quad, image = image,
		x0 = -math.huge, y0 = -math.huge, x1 = math.huge, y1 = math.huge,
	}
	local clip = quad.clip
	if clip then
		job.x0, job.y0 = X(clip.left), Y(clip.top)
		job.x1, job.y1 = X(clip.left + clip.width), Y(clip.top + clip.height)
	end
	job.masks = quad.masks and PixelMasks(quad.masks, X, Y, scale)
	for _, mask in ipairs(job.masks or {}) do
		if mask.hidesH then job.x0, job.x1 = max(job.x0, mask.x0), min(job.x1, mask.x0 + mask.width) end
		if mask.hidesV then job.y0, job.y1 = max(job.y0, mask.y0), min(job.y1, mask.y0 + mask.height) end
	end
	if job.x1 <= job.x0 or job.y1 <= job.y0 then return end
	local pos = quad.pos
	if quad.glyph or IsRect(pos) then
		PaintRect(job, X(pos[1]), Y(pos[2]), X(pos[7]), Y(pos[8]))
		return
	end
	local corners = {}
	for index = 1, #pos, 2 do corners[#corners + 1] = { X(pos[index]), Y(pos[index + 1]) } end
	PaintPolygon(job, corners)
end

local function Hex(color)
	local r, g, b = color:match("^#(%x%x)(%x%x)(%x%x)$")
	if not r then return 0, 0, 0 end
	return tonumber(r, 16) / 255, tonumber(g, 16) / 255, tonumber(b, 16) / 255
end

-- Paints a scene from wowproof.quads at scale; returns RGBA bytes, width, height.
function Rasterize.Render(scene, scale)
	scale = scale or 1
	local width, height = math.ceil(scene.width * scale), math.ceil(scene.height * scale)
	local canvas = { width = width, height = height, pixels = ffi.new("float[?]", width * height * 3) }
	local br, bg, bb = Hex(scene.background)
	for index = 0, width * height - 1 do
		canvas.pixels[index * 3], canvas.pixels[index * 3 + 1], canvas.pixels[index * 3 + 2] = br, bg, bb
	end
	for _, quad in ipairs(scene.quads) do Paint(canvas, quad, scene.view, scale) end
	local bytes = ffi.new("uint8_t[?]", width * height * 4)
	for index = 0, width * height - 1 do
		for channel = 0, 2 do bytes[index * 4 + channel] = floor(canvas.pixels[index * 3 + channel] * 255 + 0.5) end
		bytes[index * 4 + 3] = 255
	end
	return ffi.string(bytes, width * height * 4), width, height
end

function Rasterize.Png(scene, scale, target)
	local rgba, width, height = Rasterize.Render(scene, scale)
	return Raster.RawToPng(rgba, width, height, target)
end

return Rasterize
