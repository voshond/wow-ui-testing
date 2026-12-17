local Layout = require("wowproof.layout")
local Paint = require("wowproof.paint")
local Quads = require("wowproof.quads")
local Rasterize = require("wowproof.rasterize")
local Glyphs = require("wowproof.glyphs")
local FakeScene = require("wowproof.spec.fake_scene")

local function SystemFont()
	local pipe = io.popen("fc-match -f '%{file}' sans 2>/dev/null")
	local file = pipe and pipe:read("*a")
	if pipe then pipe:close() end
	if file and file:match("%.[ot]tf$") then return file end
	return nil
end

describe("wowproof quads", function()
	local scene, frame

	before_each(function()
		scene = FakeScene.New()
		frame = scene.Node("Frame", scene.screen, {
			name = "Frame", width = 4, height = 2, points = { { point = "TOPLEFT", x = 0, y = 0 } },
		})
	end)

	local function Render(options)
		options = options or {}
		options.adapter, options.root = scene.adapter, frame
		options.layout = Layout.New(scene.adapter, { width = 400, height = 300 })
		options.pad = 0
		options.context = Quads.Context
		options.background = options.background or "#000000"
		return Paint.Render(options)
	end

	local function Pixel(rgba, width, x, y)
		local offset = (y * width + x) * 4
		return rgba:byte(offset + 1), rgba:byte(offset + 2), rgba:byte(offset + 3)
	end

	it("emits colour textures as quads with corner colours", function()
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { color = { 1, 0, 0, 0.5 } } })
		local quads = Render().quads
		assert.equals(1, #quads)
		assert.same({ 0, 0, 0, 2, 4, 0, 4, 2 }, quads[1].pos)
		assert.same({ 1, 0, 0, 0.5 }, quads[1].colors[1])
	end)

	it("runs horizontal gradients left to right and vertical ones bottom to top", function()
		local texture = scene.Node("Texture", frame, { points = { { all = true } },
			texture = { gradient = { orientation = "HORIZONTAL", from = { 1, 0, 0, 1 }, to = { 0, 0, 1, 1 } } } })
		local rgba, width = Rasterize.Render(Render(), 1)
		assert.is_true(select(1, Pixel(rgba, width, 0, 0)) > 150)
		assert.is_true(select(3, Pixel(rgba, width, 3, 0)) > 150)
		texture.texture.gradient.orientation = "VERTICAL"
		rgba, width = Rasterize.Render(Render(), 1)
		assert.is_true(select(3, Pixel(rgba, width, 0, 0)) > 100)
		assert.is_true(select(1, Pixel(rgba, width, 0, 1)) > 100)
	end)

	it("adds ADD textures instead of screening them", function()
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { color = { 0.5, 0.5, 0.5, 1 } } })
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { color = { 0.25, 0.75, 0, 1 }, blend = "ADD" } })
		local rgba, width = Rasterize.Render(Render(), 1)
		local r, g, b = Pixel(rgba, width, 1, 1)
		assert.same({ 191, 255, 128 }, { r, g, b })
	end)

	describe("shading", function()
		local function Fill(color, fields)
			fields = fields or {}
			fields.color = color
			return scene.Node("Texture", frame, { points = { { all = true } }, texture = fields })
		end

		local function Center(options)
			local rgba, width = Rasterize.Render(Render(options), 1)
			return { Pixel(rgba, width, 1, 1) }
		end

		it("adds ADD textures by their alpha", function()
			Fill({ 0.5, 0.5, 0.5, 1 })
			Fill({ 0.5, 0.5, 0.5, 0.5 }, { blend = "ADD" })
			assert.same({ 191, 191, 191 }, Center())
		end)

		it("multiplies MOD textures into what is under them", function()
			Fill({ 1, 0.5, 0.25, 1 })
			Fill({ 0.5, 0.5, 0.5, 1 }, { blend = "MOD" })
			assert.same({ 128, 64, 32 }, Center())
		end)

		it("draws ALPHAKEY textures opaque above the threshold and not at all below it", function()
			local texture = Fill({ 1, 1, 1, 0.9 }, { blend = "ALPHAKEY" })
			assert.same({ 255, 255, 255 }, Center())
			texture.texture.color[4] = 0.75
			assert.same({ 0, 0, 0 }, Center())
			texture.texture.blend = nil
			assert.same({ 191, 191, 191 }, Center())
		end)

		it("draws DISABLE textures opaque whatever their alpha", function()
			Fill({ 1, 1, 1, 0.2 }, { blend = "DISABLE" })
			assert.same({ 255, 255, 255 }, Center())
		end)

		it("greys a desaturated colour texture by luma", function()
			local texture = Fill({ 1, 0, 0, 1 }, { desaturation = 1 })
			assert.same({ 76, 76, 76 }, Center())
			texture.texture.desaturation = 0.5
			assert.same({ 166, 38, 38 }, Center())
		end)

		it("multiplies a colour texture by its gradient", function()
			Fill({ 0.5, 0.5, 0.5, 1 }, { gradient = { orientation = "HORIZONTAL", from = { 1, 0, 0, 1 }, to = { 1, 0, 0, 1 } } })
			assert.same({ 128, 0, 0 }, Center())
		end)

		local tool = require("wowproof.raster").ImageTool()
		if tool then
			local Raster = require("wowproof.raster")
			local dir, png

			before_each(function()
				dir = io.popen("mktemp -d"):read("*l")
				-- One texel, red at full and green at half.
				png = Raster.RawToPng(string.char(255, 128, 0, 255), 1, 1, dir .. "/texel.png")
			end)

			after_each(function()
				os.execute("rm -rf " .. Raster.Quote(dir))
			end)

			local function Image() return png, 1, 1 end

			it("greys a desaturated file texture by luma", function()
				scene.Node("Texture", frame, { points = { { all = true } }, texture = { file = "Texel", desaturation = 1 } })
				-- 0.299 * 1 + 0.587 * 128 / 255 = 0.5937
				assert.same({ 151, 151, 151 }, Center({ image = Image }))
			end)

			it("multiplies a file texture by its gradient's corner colours", function()
				local texture = scene.Node("Texture", frame, { points = { { all = true } }, texture = { file = "Texel",
					gradient = { orientation = "HORIZONTAL", from = { 0, 0, 0, 1 }, to = { 1, 1, 1, 1 } } } })
				local result = Render({ image = Image })
				assert.equals(1, #result.quads)
				assert.equals(png, result.quads[1].image)
				local rgba, width = Rasterize.Render(result, 1)
				-- Pixel centres at 1/8 and 7/8 of the way: 255 * 0.125 and 128 * 0.875.
				assert.same({ 32, 16, 0 }, { Pixel(rgba, width, 0, 0) })
				assert.same({ 223, 112, 0 }, { Pixel(rgba, width, 3, 0) })
				-- Vertical runs bottom to top: the top row at 3/4, the bottom row at 1/4.
				texture.texture.gradient.orientation = "VERTICAL"
				rgba, width = Rasterize.Render(Render({ image = Image }), 1)
				assert.same({ 191, 96, 0 }, { Pixel(rgba, width, 0, 0) })
				assert.same({ 64, 32, 0 }, { Pixel(rgba, width, 0, 1) })
			end)

			it("shares one gradient across nine-slice pieces", function()
				frame.width = 8
				local red = string.char(255, 0, 0, 255)
				local strip = Raster.RawToPng(red:rep(3), 3, 1, dir .. "/strip.png")
				scene.Node("Texture", frame, { points = { { all = true } }, texture = { file = "Strip", slice = { 1, 0, 1, 0 },
					gradient = { orientation = "HORIZONTAL", from = { 0, 0, 0, 1 }, to = { 1, 1, 1, 1 } } } })
				local result = Render({ image = function() return strip, 3, 1 end })
				assert.equals(3, #result.quads)
				local rgba, width = Rasterize.Render(result, 1)
				-- Each pixel takes the gradient at its place in the whole texture: 1/16, 7/16 and 15/16.
				assert.equals(16, (Pixel(rgba, width, 0, 0)))
				assert.equals(112, (Pixel(rgba, width, 3, 0)))
				assert.equals(239, (Pixel(rgba, width, 7, 0)))
			end)
		end
	end)

	it("clips quads to their clip rect", function()
		frame.clips = true
		scene.adapter.ClipsChildren = function(node) return node.clips == true end
		scene.Node("Texture", frame, { width = 8, height = 2, points = { { point = "TOPLEFT", x = 2, y = 0 } },
			texture = { color = { 1, 1, 1, 1 } } })
		local rgba, width = Rasterize.Render(Render(), 1)
		assert.equals(0, (Pixel(rgba, width, 1, 0)))
		assert.equals(255, (Pixel(rgba, width, 3, 0)))
		assert.equals(4, width)
	end)

	describe("status bar fills", function()
		local bar, fill

		before_each(function()
			frame.width, frame.height = 100, 10
			scene.adapter.FillOf = function(node) return node.fillOf end
			bar = scene.Node("StatusBar", frame, { points = { { all = true } }, bar = { min = 0, max = 100, value = 35 } })
			fill = scene.Node("Texture", bar, { texture = { file = "Bar.tga", texCoords = { 0, 1, 0, 0.5 } } })
			fill.fillOf = bar
		end)

		local function FillQuad(scale)
			local quads = Render({ image = function() return "Bar.png", 64, 8 end, scale = scale }).quads
			assert.equals(1, #quads)
			return quads[1]
		end

		local function Near(expected, got)
			assert.equals(#expected, #got)
			for index, value in ipairs(expected) do
				if math.abs(value - got[index]) > 1e-9 then assert.same(expected, got) end
			end
		end

		it("shrinks the fill and crops its texture by the same fraction, over the fill's own texture coordinates", function()
			local quad = FillQuad()
			Near({ 0, 0, 0, 10, 35, 0, 35, 10 }, quad.pos)
			Near({ 0, 0, 0, 1, 0.35, 0, 0.35, 1 }, quad.uv)
		end)

		it("crops from the end for reverse fill and the REVERSE style", function()
			bar.bar.reverse = true
			Near({ 65, 0, 65, 10, 100, 0, 100, 10 }, FillQuad().pos)
			Near({ 0.65, 0, 0.65, 1, 1, 0, 1, 1 }, FillQuad().uv)
			bar.bar.reverse, bar.bar.fillStyle = false, "REVERSE"
			Near({ 0.65, 0, 0.65, 1, 1, 0, 1, 1 }, FillQuad().uv)
		end)

		it("grows the CENTER style from the middle", function()
			bar.bar.fillStyle = "CENTER"
			-- At 2 device pixels per unit the half-unit edges stay where they are.
			local quad = FillQuad(2)
			Near({ 32.5, 0, 32.5, 10, 67.5, 0, 67.5, 10 }, quad.pos)
			Near({ 0.325, 0, 0.325, 1, 0.675, 0, 0.675, 1 }, quad.uv)
		end)

		it("fills vertical bars from the bottom and rotates their texture on request", function()
			frame.width, frame.height = 10, 100
			bar.bar.orientation = "VERTICAL"
			local quad = FillQuad()
			Near({ 0, 65, 0, 100, 10, 65, 10, 100 }, quad.pos)
			Near({ 0, 0.65, 0, 1, 1, 0.65, 1, 1 }, quad.uv)
			bar.bar.rotatesTexture = true
			Near({ 0.35, 0, 0, 0, 0.35, 1, 0, 1 }, FillQuad().uv)
			bar.bar.reverse = true
			Near({ 0, 0, 0, 35, 10, 0, 10, 35 }, FillQuad().pos)
			Near({ 1, 0, 0.65, 0, 1, 1, 0.65, 1 }, FillQuad().uv)
		end)

		it("shows an empty range full, except with STANDARD_NO_RANGE_FILL", function()
			bar.bar.max, bar.bar.value = 0, 0
			Near({ 0, 0, 0, 10, 100, 0, 100, 10 }, FillQuad().pos)
			bar.bar.fillStyle = "STANDARD_NO_RANGE_FILL"
			assert.equals(0, #Render({ image = function() return "Bar.png", 64, 8 end }).quads)
		end)
	end)

	describe("masks", function()
		local CIRCLE = "Interface\\CharacterFrame\\TempPortraitAlphaMask"
		local BLACK = "CLAMPTOBLACKADDITIVE"
		local icon

		before_each(function()
			frame.width, frame.height = 16, 16
			icon = scene.Node("Texture", frame, { points = { { all = true } }, texture = { color = { 1, 1, 1, 1 } } })
		end)

		local function Mask(texture, fields)
			local mask = scene.Node("MaskTexture", frame, fields or { points = { { all = true } } })
			mask.texture = texture
			icon.masks = icon.masks or {}
			icon.masks[#icon.masks + 1] = mask
			return mask
		end

		local function Lit(rgba, width, height)
			local total = 0
			for y = 0, height - 1 do
				for x = 0, width - 1 do total = total + Pixel(rgba, width, x, y) end
			end
			return total / 255
		end

		it("draws a square texture under a circular mask round", function()
			Mask({ file = CIRCLE, wrapH = BLACK, wrapV = BLACK })
			local result = Render()
			assert.is_not_nil(Quads.Dump(result):find(" mask=0,0,16,16:ellipse", 1, true))
			local rgba, width, height = Rasterize.Render(result, 1)
			assert.equals(0, (Pixel(rgba, width, 0, 0)))
			assert.equals(0, (Pixel(rgba, width, 1, 1)))
			assert.equals(0, (Pixel(rgba, width, 15, 15)))
			assert.equals(255, (Pixel(rgba, width, 8, 8)))
			assert.equals(255, (Pixel(rgba, width, 8, 1)))
			-- Anti-aliased: the lit area is the disc's, pi * 8^2.
			assert.is_true(math.abs(Lit(rgba, width, height) - math.pi * 64) < 2)
		end)

		it("hides the texture outside a smaller CLAMPTOBLACK mask's rect", function()
			Mask({ file = "Interface\\Buttons\\WHITE8X8", wrapH = BLACK, wrapV = BLACK },
				{ width = 8, height = 8, points = { { point = "TOPLEFT", x = 4, y = -4 } } })
			local rgba, width, height = Rasterize.Render(Render(), 1)
			assert.equals(0, (Pixel(rgba, width, 3, 8)))
			assert.equals(255, (Pixel(rgba, width, 4, 4)))
			assert.equals(255, (Pixel(rgba, width, 11, 11)))
			assert.equals(0, (Pixel(rgba, width, 12, 8)))
			assert.equals(64, Lit(rgba, width, height))
		end)

		it("stretches a CLAMP mask's edge beyond its rect", function()
			Mask({ file = "Interface\\Buttons\\WHITE8X8" }, { width = 8, height = 8, points = { { point = "TOPLEFT", x = 4, y = -4 } } })
			local rgba, width, height = Rasterize.Render(Render(), 1)
			assert.equals(256, Lit(rgba, width, height))
		end)

		it("multiplies the masks of a texture", function()
			Mask({ file = CIRCLE, wrapH = BLACK, wrapV = BLACK })
			Mask({ color = { 1, 1, 1, 0.5 } })
			local rgba, width = Rasterize.Render(Render(), 1)
			assert.equals(128, (Pixel(rgba, width, 8, 8)))
			assert.equals(0, (Pixel(rgba, width, 0, 0)))
		end)

		local tool = require("wowproof.raster").ImageTool()
		if tool then
			it("samples the alpha of the mask's own image", function()
				local Raster = require("wowproof.raster")
				local dir = io.popen("mktemp -d"):read("*l")
				-- Opaque on the left half, clear on the right.
				local png = Raster.RawToPng(string.char(255, 255, 255, 255, 255, 255, 255, 0), 2, 1, dir .. "/mask.png")
				Mask({ file = "Interface\\Masks\\Half", wrapH = BLACK, wrapV = BLACK })
				local rgba, width = Rasterize.Render(Render({ image = function() return png, 2, 1 end }), 1)
				os.execute("rm -rf " .. Raster.Quote(dir))
				assert.equals(255, (Pixel(rgba, width, 0, 8)))
				assert.equals(0, (Pixel(rgba, width, 15, 8)))
			end)
		end
	end)

	local function Near(expected, got)
		assert.equals(#expected, #got)
		for index, value in ipairs(expected) do
			if math.abs(value - got[index]) > 1e-9 then assert.same(expected, got) end
		end
	end

	local function Lit(rgba, width, height)
		local total = 0
		for y = 0, height - 1 do
			for x = 0, width - 1 do total = total + Pixel(rgba, width, x, y) end
		end
		return total / 255
	end

	describe("rotation and texture coordinates", function()
		it("turns the shown coordinates counterclockwise around their centre or a given point", function()
			-- A quarter turn: the upper left corner shows the texture's upper right.
			Near({ 1, 0, 0, 0, 1, 1, 0, 1 }, Paint.RotateCoords(nil, math.pi / 2))
			Near({ 0, 1, 1, 1, 0, 0, 1, 0 }, Paint.RotateCoords(nil, -math.pi / 2))
			-- Inside an atlas's sub-rectangle.
			Near({ 0.5, 0, 0.25, 0, 0.5, 1, 0.25, 1 }, Paint.RotateCoords({ 0.25, 0.5, 0, 1 }, math.pi / 2))
			-- Around the upper left corner, a half turn.
			Near({ 0, 0, 0, -1, -1, 0, -1, -1 }, Paint.RotateCoords(nil, math.pi, { x = 0, y = 0 }))
		end)

		local tool = require("wowproof.raster").ImageTool()
		if not tool then return end

		local Raster = require("wowproof.raster")
		local dir, png

		before_each(function()
			dir = io.popen("mktemp -d"):read("*l")
			-- Red upper left, green upper right, blue lower left, white lower right.
			png = Raster.RawToPng(string.char(255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255), 2, 2, dir .. "/quarters.png")
		end)

		after_each(function()
			os.execute("rm -rf " .. Raster.Quote(dir))
		end)

		local function Quarters(texture)
			frame.width, frame.height, frame.children = 16, 16, {}
			texture.file = "Quarters.tga"
			scene.Node("Texture", frame, { points = { { all = true } }, texture = texture })
			local result = Render({ image = function() return png, 2, 2 end })
			local rgba, width = Rasterize.Render(result, 1)
			local function At(x, y) return { Pixel(rgba, width, x, y) } end
			return { At(2, 2), At(13, 2), At(2, 13), At(13, 13) }, result.quads[1]
		end

		local RED, GREEN, BLUE, WHITE = { 255, 0, 0 }, { 0, 255, 0 }, { 0, 0, 255 }, { 255, 255, 255 }

		it("draws SetRotation turned counterclockwise", function()
			assert.same({ GREEN, WHITE, RED, BLUE }, (Quarters({ rotation = math.pi / 2 })))
			assert.same({ BLUE, RED, WHITE, GREEN }, (Quarters({ rotation = -math.pi / 2 })))
			assert.same({ WHITE, BLUE, GREEN, RED }, (Quarters({ rotation = math.pi })))
		end)

		it("stretches a rotated texture's edge instead of repeating it, unless it repeats", function()
			local _, quad = Quarters({ rotation = math.pi / 4 })
			assert.is_false(quad.wrap)
			_, quad = Quarters({ rotation = math.pi / 4, wrapH = "REPEAT", wrapV = "REPEAT" })
			assert.is_true(quad.wrap)
		end)

		it("draws 8-value texture coordinates turned a quarter and mirrored", function()
			-- Upper left shows the texture's lower left: a clockwise quarter turn.
			assert.same({ BLUE, RED, WHITE, GREEN }, (Quarters({ texCoords = { 0, 1, 1, 1, 0, 0, 1, 0 } })))
			-- Mirrored left to right, as 8 values and as 4.
			assert.same({ GREEN, RED, WHITE, BLUE }, (Quarters({ texCoords = { 1, 0, 1, 1, 0, 0, 0, 1 } })))
			assert.same({ GREEN, RED, WHITE, BLUE }, (Quarters({ texCoords = { 1, 0, 0, 1 } })))
			-- Mirrored top to bottom.
			assert.same({ BLUE, WHITE, RED, GREEN }, (Quarters({ texCoords = { 0, 1, 1, 0 } })))
		end)
	end)

	describe("lines", function()
		local line

		before_each(function()
			frame.width, frame.height = 20, 20
			scene.adapter.Line = function(node) return node.line end
			line = scene.Node("Line", frame, { texture = { color = { 1, 1, 1, 1 } } })
		end)

		local function Ends(x1, y1, x2, y2, thickness)
			line.line = {
				startPoint = { point = "TOPLEFT", x = x1, y = -y1 },
				endPoint = { point = "TOPLEFT", x = x2, y = -y2 },
				thickness = thickness,
			}
		end

		it("draws a diagonal line as a quad its thickness across", function()
			Ends(2, 2, 18, 18, 2)
			local result = Render()
			local half = math.sqrt(2) / 2
			Near({ 2 + half, 2 - half, 2 - half, 2 + half, 18 + half, 18 - half, 18 - half, 18 + half }, result.quads[1].pos)
			local rgba, width, height = Rasterize.Render(result, 1)
			assert.equals(255, (Pixel(rgba, width, 10, 10)))
			assert.equals(0, (Pixel(rgba, width, 15, 5)))
			assert.equals(0, (Pixel(rgba, width, 5, 15)))
			-- Anti-aliased: the lit area is the line's, its length times 2.
			assert.is_true(math.abs(Lit(rgba, width, height) - 16 * math.sqrt(2) * 2) < 1.5)
		end)

		it("draws nothing for a line without both ends or thickness", function()
			line.line = { startPoint = { point = "TOPLEFT", x = 0, y = 0 }, thickness = 1 }
			assert.equals(0, #Render().quads)
			Ends(0, 0, 20, 20, 0)
			assert.equals(0, #Render().quads)
		end)

		it("clips a slanted line to its clip rect", function()
			frame.clips = true
			scene.adapter.ClipsChildren = function(node) return node.clips == true end
			Ends(0, 0, 40, 40, 2)
			local rgba, width = Rasterize.Render(Render(), 1)
			assert.equals(20, width)
			assert.equals(255, (Pixel(rgba, width, 19, 19)))
		end)

		it("applies the line's masks", function()
			Ends(0, 10, 20, 10, 4)
			line.masks = { scene.Node("MaskTexture", frame, {
				width = 10, height = 20, points = { { point = "TOPLEFT", x = 0, y = 0 } },
				texture = { file = "Interface\\Buttons\\WHITE8X8", wrapH = "CLAMPTOBLACKADDITIVE", wrapV = "CLAMPTOBLACKADDITIVE" },
			}) }
			Ends(0, 10, 20, 15, 4)
			local rgba, width, height = Rasterize.Render(Render(), 1)
			assert.equals(0, (Pixel(rgba, width, 15, 14)))
			assert.is_true(Pixel(rgba, width, 5, 11) > 200)
			assert.is_true(math.abs(Lit(rgba, width, height) - math.sqrt(20 * 20 + 5 * 5) * 4 / 2) < 2)
		end)
	end)

	describe("wedges", function()
		local function Wedge(from, to)
			local context = setmetatable({}, Quads.Context)
			context:FillWedge({ x = 8, y = 8 }, 8, from, to, { 1, 1, 1, 1 }, 1)
			return Rasterize.Render(context:Finish({ left = 0, top = 0 }, 16, 16, "#000000"), 1)
		end

		it("fills a circle sector clockwise from 12 o'clock", function()
			local rgba, width, height = Wedge(0, math.pi / 2)
			assert.equals(255, (Pixel(rgba, width, 12, 4)))
			assert.equals(0, (Pixel(rgba, width, 4, 4)))
			assert.equals(0, (Pixel(rgba, width, 12, 12)))
			assert.is_true(math.abs(Lit(rgba, width, height) - math.pi * 16) < 1.5)
		end)

		it("fills a whole circle without seams between its triangles", function()
			local rgba, width, height = Wedge(0, 2 * math.pi)
			for y = 2, 13 do
				for x = 2, 13 do
					if (x + 0.5 - 8) ^ 2 + (y + 0.5 - 8) ^ 2 < 36 then assert.equals(255, (Pixel(rgba, width, x, y))) end
				end
			end
			assert.is_true(math.abs(Lit(rgba, width, height) - math.pi * 64) < 2)
		end)
	end)

	describe("cooldowns", function()
		local cooldown

		-- A 16 by 16 cooldown 1 second into 4 (25%), its swipe only, over white
		-- unless `bare`.
		before_each(function()
			frame.width, frame.height = 16, 16
			scene.adapter.Cooldown = function(node) return node.cooldown end
		end)

		local function Build(fields, bare)
			if not bare then scene.Node("Texture", frame, { points = { { all = true } }, texture = { color = { 1, 1, 1, 1 } } }) end
			local state = { start = 10, duration = 4, now = 11, drawSwipe = true, hideCountdownNumbers = true }
			for key, value in pairs(fields or {}) do state[key] = value end
			cooldown = scene.Node("Cooldown", frame, { points = { { all = true } }, level = 1, cooldown = state })
			return state
		end

		local function Shades(options)
			local rgba, width = Rasterize.Render(Render(options), 1)
			-- Top right, bottom right, bottom left and top left quarters.
			local shades = {}
			for index, point in ipairs({ { 12, 4 }, { 12, 12 }, { 4, 12 }, { 4, 4 } }) do
				shades[index] = (Pixel(rgba, width, point[1], point[2]))
			end
			return shades
		end

		-- White under CooldownFrameTemplate's black at 0.64.
		local DARK = 92

		it("darkens the remaining 75% clockwise from the hand at 3 o'clock", function()
			Build()
			assert.same({ 255, DARK, DARK, DARK }, Shades())
		end)

		it("darkens the elapsed 25% with SetReverse", function()
			Build({ reverse = true })
			assert.same({ DARK, 255, 255, 255 }, Shades())
		end)

		it("draws no swipe without SetDrawSwipe and the swipe colour with SetSwipeColor", function()
			local state = Build({ drawSwipe = false })
			assert.same({ 255, 255, 255, 255 }, Shades())
			state.drawSwipe, state.swipeColor = true, { 1, 0, 0, 1 }
			local rgba, width = Rasterize.Render(Render(), 1)
			assert.same({ 255, 0, 0 }, { Pixel(rgba, width, 4, 12) })
			assert.same({ 255, 255, 255 }, { Pixel(rgba, width, 12, 4) })
		end)

		it("draws nothing once finished, cleared or without a duration", function()
			local state = Build()
			for _, change in ipairs({ { now = 14 }, { now = 20 }, { start = false }, { duration = 0 } }) do
				state.start, state.duration, state.now = 10, 4, 11
				for key, value in pairs(change) do state[key] = value or nil end
				state.hideCountdownNumbers = false
				assert.equals(1, #Render({ fontFile = function() return "unused.ttf" end }).quads)
			end
		end)

		it("stretches the swipe texture over the frame, tinted by the swipe colour", function()
			Build({ swipeTexture = "Swipe", swipeColor = { 1, 0, 0, 0.5 } }, true)
			local quads = Render({ image = function() return "swipe.png", 16, 16 end }).quads
			assert.is_true(#quads > 1)
			for _, quad in ipairs(quads) do
				assert.equals("swipe.png", quad.image)
				assert.same({ 0.5, 0.5 }, { quad.uv[1], quad.uv[2] })
				assert.same({ 1, 0, 0, 0.5 }, quad.colors[1])
				assert.same({ 0, 0, 16, 16 }, { quad.clip.left, quad.clip.top, quad.clip.width, quad.clip.height })
			end
		end)

		it("turns the edge texture's frame-sized quad to the hand with SetDrawEdge", function()
			local state = Build({ drawSwipe = false, drawEdge = true, edgeTexture = "Edge", edgeScale = 1.5 }, true)
			local quads = Render({ image = function() return "edge.png", 16, 16 end }).quads
			assert.equals(1, #quads)
			assert.equals("edge.png", quads[1].image)
			-- A quarter turn clockwise: the upper left corner goes to the upper right.
			local expected = { 20, -4, -4, -4, 20, 20, -4, 20 }
			for index, value in ipairs(expected) do assert.is_true(math.abs(quads[1].pos[index] - value) < 1e-9) end
			state.drawEdge = false
			assert.equals(0, #Render({ image = function() return "edge.png", 16, 16 end }).quads)
		end)

		it("falls back to the classic edge art when the edge texture can't be loaded", function()
			Build({ drawSwipe = false, drawEdge = true, edgeTexture = "Missing" }, true)
			local quads = Render({ image = function(file)
				if file == "Interface\\Cooldown\\edge" then return "classic.png", 16, 16 end
			end }).quads
			assert.equals(1, #quads)
			assert.equals("classic.png", quads[1].image)
		end)

		it("draws a gold line from the centre to the hand without the edge art", function()
			Build({ drawSwipe = false, drawEdge = true }, true)
			local rgba, width = Rasterize.Render(Render(), 1)
			assert.same({ 128, 108, 51 }, { Pixel(rgba, width, 12, 8) })
			assert.same({ 0, 0, 0 }, { Pixel(rgba, width, 4, 8) })
			assert.same({ 0, 0, 0 }, { Pixel(rgba, width, 8, 4) })
		end)

		it("counts down in seconds, then minutes, hours and days, rounded up", function()
			assert.same({ "1", "3", "60", "2m", "60m", "2h", "2d" }, {
				Quads.Countdown(0.2), Quads.Countdown(2.5), Quads.Countdown(59.5), Quads.Countdown(90),
				Quads.Countdown(3599), Quads.Countdown(3700), Quads.Countdown(90000),
			})
		end)

		local font = SystemFont()
		if font then
			it("draws the countdown number centred unless SetHideCountdownNumbers", function()
				local state = Build({ hideCountdownNumbers = false }, true)
				local function Glyphs()
					local glyphs = {}
					for _, quad in ipairs(Render({ fontFile = function() return font end }).quads) do
						if quad.glyph then glyphs[#glyphs + 1] = quad end
					end
					return glyphs
				end
				-- "3", its outline under it.
				local glyphs = Glyphs()
				assert.equals(2, #glyphs)
				assert.same({ 0, 0, 0, 1 }, glyphs[1].colors[1])
				assert.same({ 1, 1, 1, 1 }, glyphs[2].colors[1])
				local middle = (glyphs[2].pos[1] + glyphs[2].pos[5]) / 2
				assert.is_true(math.abs(middle - 8) < 1.5)
				state.hideCountdownNumbers = true
				assert.equals(0, #Glyphs())
			end)
		end
	end)

	local font = SystemFont()
	if font then
		it("measures text with the font's own advances and kerning", function()
			local sized = Glyphs.Sized(font, 20)
			assert.is_true(Glyphs.Width(sized, "WWW") > Glyphs.Width(sized, "iii"))
			assert.equals(Glyphs.Width(sized, "ab"), Glyphs.Width(sized, "a") + Glyphs.Width(sized, "b") + Glyphs.Kerning(sized,
				Glyphs.Glyph(sized, 97).index, Glyphs.Glyph(sized, 98).index))
		end)

		it("draws glyph quads and breaks lines at |n", function()
			frame.width, frame.height = 60, 40
			scene.Node("FontString", frame, { points = { { all = true } }, text = { text = "Ab|nCd", size = 10 } })
			local result = Render({ fontFile = function() return font end })
			local tops = {}
			for _, quad in ipairs(result.quads) do
				assert.is_true(quad.glyph)
				tops[#tops + 1] = quad.pos[2]
			end
			assert.equals(4, #result.quads)
			assert.is_true(tops[3] > tops[1] + 5)
		end)

		it("draws the shadow first, at its offset in its colour", function()
			frame.width, frame.height = 60, 40
			local node = scene.Node("FontString", frame, { points = { { all = true } }, text = { text = "Ab", size = 10 } })
			local plain = Render({ fontFile = function() return font end }).quads
			node.text.shadow = { x = 1, y = -1, color = { 0.2, 0.2, 0.2, 0.5 } }
			local shadowed = Render({ fontFile = function() return font end }).quads
			assert.equals(2 * #plain, #shadowed)
			for index, quad in ipairs(plain) do
				local shadow, glyph = shadowed[index], shadowed[#plain + index]
				assert.same(quad.pos, glyph.pos)
				assert.equals(quad.pos[1] + 1, shadow.pos[1])
				assert.equals(quad.pos[2] + 1, shadow.pos[2])
				assert.same({ 0.2, 0.2, 0.2, 0.5 }, shadow.colors[1])
			end
		end)

		it("strokes OUTLINE and THICKOUTLINE text under the glyphs", function()
			frame.width, frame.height = 60, 40
			local node = scene.Node("FontString", frame, { points = { { all = true } }, text = { text = "o", size = 20, flags = "OUTLINE" } })
			local thin = Render({ fontFile = function() return font end }).quads
			node.text.flags = "THICKOUTLINE"
			local thick = Render({ fontFile = function() return font end }).quads
			assert.equals(2, #thin)
			assert.same({ 0, 0, 0, 1 }, thin[1].colors[1])
			local function Width(quad) return quad.pos[5] - quad.pos[1] end
			assert.is_true(Width(thin[1]) > Width(thin[2]))
			assert.is_true(Width(thick[1]) > Width(thin[1]))
			assert.same(thin[2].pos, thick[2].pos)
		end)

		it("ends a string too wide for its region in ..., inside the region", function()
			frame.width, frame.height = 50, 20
			scene.Node("FontString", frame, { points = { { all = true } },
				text = { text = "The quick brown fox jumps over the lazy dog.", size = 10, wordWrap = false, justifyH = "LEFT" } })
			local quads = Render({ fontFile = function() return font end }).quads
			local dot = Glyphs.Glyph(Glyphs.Sized(font, 10), 46)
			for index = #quads - 2, #quads do assert.equals(dot, quads[index].image) end
			for _, quad in ipairs(quads) do
				assert.is_true(quad.pos[5] <= 51)
				assert.same({ -1, -1e6, 52, 2e6 }, { quad.clip.left, quad.clip.top, quad.clip.width, quad.clip.height })
			end
		end)
	end
end)
