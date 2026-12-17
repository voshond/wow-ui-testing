-- Software rasteriser for wowproof.quads scenes (LuaJIT ffi). It blends in
-- sRGB like the client: BLEND is source over, ADD adds, MOD multiplies,
-- ALPHAKEY draws opaque where alpha passes its threshold and DISABLE draws
-- opaque everywhere. A quad's masks multiply its alpha per pixel, and its
-- desaturation greys its colour by luma before it blends.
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

local function Paint(canvas, quad, view, scale)
	local W, H, pixels = canvas.width, canvas.height, canvas.pixels
	local pos = quad.pos
	local function X(value) return (value - view.left) * scale end
	local function Y(value) return (value - view.top) * scale end
	-- Quads from paint are axis-aligned rectangles: UL and LR span them.
	local x0, y0, x1, y1 = X(pos[1]), Y(pos[2]), X(pos[7]), Y(pos[8])
	local image = quad.image
	local glyph = quad.glyph
	if glyph then
		x0, y0 = floor(x0 + 0.5), floor(y0 + 0.5)
		x1, y1 = x0 + image.width, y0 + image.height
	elseif type(image) == "string" then
		image = Image(image)
		if not image then return end
	end
	local cx0, cy0, cx1, cy1 = x0, y0, x1, y1
	local clip = quad.clip
	if clip then
		cx0, cy0 = max(cx0, X(clip.left)), max(cy0, Y(clip.top))
		cx1, cy1 = min(cx1, X(clip.left + clip.width)), min(cy1, Y(clip.top + clip.height))
	end
	local masks = quad.masks and PixelMasks(quad.masks, X, Y, scale)
	for _, mask in ipairs(masks or {}) do
		if mask.hidesH then cx0, cx1 = max(cx0, mask.x0), min(cx1, mask.x0 + mask.width) end
		if mask.hidesV then cy0, cy1 = max(cy0, mask.y0), min(cy1, mask.y0 + mask.height) end
	end
	if cx1 <= cx0 or cy1 <= cy0 then return end
	local width, height = x1 - x0, y1 - y0
	local uv, colors = quad.uv, quad.colors
	local uvCorners = UVCorners(uv)
	local flat = colors[1] == colors[2] and colors[1] == colors[3] and colors[1] == colors[4]
	local blend = quad.blend or "BLEND"
	local desaturation = quad.desaturation or 0
	local wrap = quad.wrap
	for py = max(0, floor(cy0)), min(H - 1, floor(cy1 - 1e-9)) do
		local coverY = Overlap(cy0, cy1, py)
		local t = (py + 0.5 - y0) / height
		for px = max(0, floor(cx0)), min(W - 1, floor(cx1 - 1e-9)) do
			local coverage = coverY * Overlap(cx0, cx1, px)
			local s = (px + 0.5 - x0) / width
			local cr, cg, cb, ca
			if flat then
				local color = colors[1]
				cr, cg, cb, ca = color[1], color[2], color[3], color[4]
			else
				cr, cg, cb, ca = Lerp4(colors, s, t, 1), Lerp4(colors, s, t, 2), Lerp4(colors, s, t, 3), Lerp4(colors, s, t, 4)
			end
			local r, g, b, a = cr, cg, cb, ca
			if glyph then
				a = ca * image.alpha[(py - y0) * image.width + (px - x0)] / 255
			elseif image then
				local u, v = Lerp4(uvCorners, s, t, 1), Lerp4(uvCorners, s, t, 2)
				local tr, tg, tb, ta = Sample(image, u, v, wrap)
				r, g, b, a = tr * cr, tg * cg, tb * cb, ta * ca
			end
			if desaturation > 0 then
				local gray = r * 0.299 + g * 0.587 + b * 0.114
				r, g, b = r + (gray - r) * desaturation, g + (gray - g) * desaturation, b + (gray - b) * desaturation
			end
			if masks then
				for _, mask in ipairs(masks) do
					if a <= 0 then break end
					a = a * MaskAlpha(mask, px, py)
				end
			end
			if blend == "ALPHAKEY" then
				a = a > ALPHAKEY_THRESHOLD and 1 or 0
			elseif blend == "DISABLE" then
				a = 1
			end
			a = a * coverage
			if a > 0 then
				local offset = (py * W + px) * 3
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
		end
	end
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
