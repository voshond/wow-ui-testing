local Layout = require("wowproof.layout")
local Paint = require("wowproof.paint")
local Quads = require("wowproof.quads")
local Scene = require("wowproof.scene")
local FakeScene = require("wowproof.spec.fake_scene")
local SystemFont = require("wowproof.spec.system_font")

describe("wowproof paint", function()
	local scene, frame

	before_each(function()
		scene = FakeScene.New()
		frame = scene.Node("Frame", scene.screen, {
			name = "Frame", width = 100, height = 20, points = { { point = "TOPLEFT", x = 10, y = -10 } },
		})
	end)

	-- The scene's quad list as Quads.Dump writes it, and the render info.
	local function Render(root, options)
		options = options or {}
		options.adapter, options.root = scene.adapter, root or frame
		options.layout = Layout.New(scene.adapter, { width = 400, height = 300 })
		options.pad = options.pad or 0
		local rendered, info = Paint.Render(options)
		return Quads.Dump(rendered), info, rendered
	end

	local function Has(dump, text)
		return dump:find(text, 1, true) ~= nil
	end

	local function Before(dump, first, second)
		return dump:find(first, 1, true) < dump:find(second, 1, true)
	end

	local function Count(dump, text)
		local count, from = 0, 1
		while true do
			local at = dump:find(text, from, true)
			if not at then return count end
			count, from = count + 1, at + 1
		end
	end

	local PLACEHOLDER = "colors=0.42,0.45,0.5,0.25/"

	it("validates adapters", function()
		assert.has_error(function() Scene.Validate({ Parent = function() end }) end)
		assert.equals(scene.adapter, Scene.Validate(scene.adapter))
	end)

	it("draws on the quad context by default", function()
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { color = { 1, 0, 0, 0.5 } } })
		local _, _, rendered = Render()
		assert.equals(1, #rendered.quads)
	end)

	it("crops to the region and draws colour textures", function()
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { color = { 1, 0, 0, 0.5 } } })
		local dump, info = Render()
		assert.equals(100, info.width)
		assert.equals(20, info.height)
		assert.is_true(Has(dump, "view 10 10 100 20"), dump)
		assert.is_true(Has(dump, "pos=10,10,10,30,110,10,110,30 uv=0,0,0,1,1,0,1,1 colors=1,0,0,0.5/"), dump)
	end)

	it("leaves out a subtree skip(region) returns true for", function()
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { color = { 1, 0, 0, 1 } } })
		local panel = scene.Node("Frame", frame, { width = 50, height = 10, points = { { point = "TOPLEFT" } } })
		scene.Node("Texture", panel, { points = { { all = true } }, texture = { color = { 0, 0, 1, 1 } } })
		local dump = Render()
		assert.is_true(Has(dump, "colors=0,0,1,1/"), dump)
		dump = Render(nil, { skip = function(region) return region == panel end })
		assert.is_false(Has(dump, "colors=0,0,1,1/"), dump)
		assert.is_true(Has(dump, "colors=1,0,0,1/"), dump)
		assert.is_true(Has(Render(nil, { skip = function(region) return region == frame end }), "colors=1,0,0,1/"))
	end)

	it("fills status bars from their value, honouring reverse and vertical fill", function()
		local bar = scene.Node("StatusBar", frame, {
			points = { { all = true } }, bar = { min = 0, max = 200, value = 50, color = { 0, 1, 0, 1 } },
		})
		local dump = Render()
		assert.is_true(Has(dump, "pos=10,10,10,30,35,10,35,30 uv=0,0,0,1,1,0,1,1 colors=0,1,0,1/"), dump)
		bar.bar.reverse = true
		dump = Render()
		assert.is_true(Has(dump, "pos=85,10,85,30,110,10,110,30 "), dump)
		bar.bar.reverse, bar.bar.orientation = false, "VERTICAL"
		dump = Render()
		assert.is_true(Has(dump, "pos=10,25,10,30,110,25,110,30 "), dump)
	end)

	it("paints by strata, level, layer, sublevel, then creation order", function()
		scene.Node("Texture", frame, { points = { { all = true } }, layer = "OVERLAY", texture = { color = { 0, 0, 1, 1 } } })
		scene.Node("Texture", frame, { points = { { all = true } }, layer = "BACKGROUND", texture = { color = { 1, 0, 0, 1 } } })
		local child = scene.Node("Frame", frame, { points = { { all = true } }, level = 5 })
		scene.Node("Texture", child, { points = { { all = true } }, layer = "BACKGROUND", texture = { color = { 0, 1, 0, 1 } } })
		local dump = Render()
		assert.is_true(Before(dump, "colors=1,0,0,1", "colors=0,0,1,1"), dump)
		assert.is_true(Before(dump, "colors=0,0,1,1", "colors=0,1,0,1"), dump)
		child.strata, frame.strata = "LOW", "HIGH"
		dump = Render()
		assert.is_true(Before(dump, "colors=0,1,0,1", "colors=1,0,0,1"), dump)
	end)

	it("skips hidden and transparent regions and multiplies alpha down the tree", function()
		local child = scene.Node("Frame", frame, { points = { { all = true } }, alpha = 0.5 })
		scene.Node("Texture", child, { points = { { all = true } }, texture = { color = { 1, 1, 1, 1 } }, alpha = 0.5 })
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { color = { 1, 0, 0, 1 } }, shown = false })
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { color = { 0, 0, 1, 1 } }, alpha = 0 })
		local dump = Render()
		assert.is_true(Has(dump, "colors=1,1,1,0.25/"), dump)
		assert.is_false(Has(dump, "colors=1,0,0,"), dump)
		assert.is_false(Has(dump, "colors=0,0,1,"), dump)
	end)

	it("refuses hidden or unplaced roots", function()
		frame.shown = false
		assert.has_error(function() Render() end)
		local loose = scene.Node("Frame", scene.screen, { width = 1, height = 1 })
		assert.has_error(function() Render(loose) end)
	end)

	local function Image(file)
		if file == "Own\\Glow.tga" then return "cache/Glow.png", 32, 32 end
	end

	it("loads each image once, tints it, and draws unresolved files as placeholders", function()
		local loads = 0
		local function Counted(file)
			loads = loads + 1
			return Image(file)
		end
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { file = "Own\\Glow.tga", vertexColor = { 1, 0.5, 0, 1 } } })
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { file = "Own\\Glow.tga" } })
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { file = "Interface\\Missing" } })
		local dump = Render(nil, { image = Counted })
		assert.equals(2, loads)
		assert.equals(2, Count(dump, "image=Glow.png"))
		assert.is_true(Has(dump, "colors=1,0.5,0,1/"), dump)
		assert.is_true(Has(dump, "pos=10,10,10,30,110,10,110,30 uv=0,0,0,1,1,0,1,1 " .. PLACEHOLDER), dump)
	end)

	it("crops images to their texture coordinates", function()
		scene.Node("Texture", frame, {
			points = { { all = true } }, texture = { file = "Own\\Glow.tga", texCoords = { 0.25, 0.5, 0, 0.25 } },
		})
		local dump = Render(nil, { image = Image })
		assert.is_true(Has(dump, "uv=0.25,0,0.25,0.25,0.5,0,0.5,0.25 "), dump)
		assert.same({ left = 0, top = 8, width = 32, height = 8 },
			Paint.SourceRect({ 0, 0.25, 0, 0.5, 1, 0.25, 1, 0.5 }, 32, 32))
		assert.same({ left = 0, top = 0, width = 32, height = 16 }, Paint.SourceRect(nil, 32, 16))
	end)

	it("maps a status bar fill's crop through the coordinates its texture shows", function()
		assert.same({ 0.5, 0.25, 0.5, 0.5, 0.625, 0.25, 0.625, 0.5 },
			Paint.MapCoords({ 0.5, 0.75, 0.25, 0.5 }, { 0, 0, 0, 1, 0.5, 0, 0.5, 1 }))
		assert.same({ 0, 0, 0, 1, 0.5, 0, 0.5, 1 }, Paint.MapCoords(nil, { 0, 0, 0, 1, 0.5, 0, 0.5, 1 }))
		scene.adapter.FillOf = function(node) return node.fillOf end
		local bar = scene.Node("StatusBar", frame, { points = { { all = true } }, bar = { min = 0, max = 4, value = 1 } })
		local fill = scene.Node("Texture", bar, { texture = { file = "Own\\Glow.tga" } })
		fill.fillOf = bar
		local dump = Render(nil, { image = Image })
		assert.is_true(Has(dump, "pos=10,10,10,30,35,10,35,30 uv=0,0,0,1,0.25,0,0.25,1 "), dump)
	end)

	it("draws atlases from their own sub-rectangle and maps later texture coordinates into it", function()
		local rect = { left = 0.5, right = 0.75, top = 0.25, bottom = 0.5 }
		local function Atlas(name)
			if name == "Known-Atlas" then return "cache/Atlas.png", 16, 8, rect end
		end
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { atlas = "Known-Atlas" } })
		scene.Node("Texture", frame, {
			points = { { all = true } }, texture = { atlas = "Known-Atlas", texCoords = { 0.625, 0.75, 0.25, 0.5 } },
		})
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { atlas = "Missing-Atlas" } })
		local dump = Render(nil, { atlas = Atlas })
		assert.is_true(Has(dump, "uv=0,0,0,1,1,0,1,1 colors=1,1,1,1/1,1,1,1/1,1,1,1/1,1,1,1 blend=BLEND image=Atlas.png"), dump)
		assert.is_true(Has(dump, "uv=0.5,0,0.5,1,1,0,1,1 colors=1,1,1,1/1,1,1,1/1,1,1,1/1,1,1,1 blend=BLEND image=Atlas.png"), dump)
		assert.is_true(Has(dump, PLACEHOLDER), dump)
		assert.same({ 1, 0, 0, 1 }, Paint.AtlasCoords({ 0.75, 0.5, 0.25, 0.5 }, rect))
		assert.same({ 0, 1, 1, 1, 0, 0, 1, 0 }, Paint.AtlasCoords({ 0.5, 0.5, 0.75, 0.5, 0.5, 0.25, 0.75, 0.25 }, rect))
		assert.is_nil(Paint.AtlasCoords(nil, rect))
	end)

	it("keeps turned and tiled texture coordinates on the quad", function()
		local coords = { 0, 2, 1, 2, 0, 0, 1, 0 }
		assert.is_true(Paint.NeedsAffine(coords))
		assert.is_false(Paint.NeedsAffine({ 0.1, 0.9, 0.1, 0.9 }))
		assert.is_true(Paint.NeedsAffine({ 1, 0, 0, 1 }))
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { file = "Own\\Glow.tga", texCoords = coords } })
		local _, _, rendered = Render(nil, { image = Image })
		assert.same(coords, rendered.quads[1].uv)
		assert.is_true(rendered.quads[1].wrap)
	end)

	it("paints Blizzard's white texture as a tinted solid", function()
		scene.Node("Texture", frame, {
			points = { { all = true } }, texture = { file = "Interface\\Buttons\\WHITE8X8", vertexColor = { 0, 0, 1, 0.5 } },
		})
		local dump = Render()
		assert.is_true(Has(dump, "colors=0,0,1,0.5/"), dump)
		assert.is_true(Has(dump, "blend=BLEND image=-\n"), dump)
	end)

	it("draws nine-slice textures with fixed corners", function()
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { file = "Own\\Glow.tga", slice = { 8, 8, 8, 8 } } })
		local dump = Render(nil, { image = Image })
		assert.equals(9, Count(dump, "image=Glow.png"))
		assert.is_true(Has(dump, "pos=10,10,10,18,18,10,18,18 uv=0,0,0,0.25,0.25,0,0.25,0.25 "), dump)
		assert.is_true(Has(dump, "pos=18,18,18,22,102,18,102,22 uv=0.25,0.25,0.25,0.75,0.75,0.25,0.75,0.75 "), dump)
		assert.is_true(Has(dump, "pos=102,22,102,30,110,22,110,30 uv=0.75,0.75,0.75,1,1,0.75,1,1 "), dump)
	end)

	it("clips children of clipping frames and keeps clipped-away content out of the crop", function()
		scene.adapter.ClipsChildren = function(node) return node.clips == true end
		local clip = scene.Node("Frame", frame, { points = { { all = true } }, clips = true })
		scene.Node("Texture", clip, {
			width = 5000, height = 20, points = { { point = "RIGHT", relativePoint = "RIGHT", x = 50 } },
			texture = { color = { 1, 0, 0, 1 } },
		})
		scene.Node("Texture", clip, {
			width = 10, height = 10, points = { { point = "LEFT", relativePoint = "RIGHT", x = 100 } },
			texture = { color = { 0, 0, 1, 1 } },
		})
		local dump, info = Render()
		assert.equals(100, info.width)
		assert.is_true(Has(dump, "pos=-4840,10,-4840,30,160,10,160,30 "), dump)
		assert.is_true(Has(dump, "colors=1,0,0,1/1,0,0,1/1,0,0,1/1,0,0,1 blend=BLEND image=- clip=10,10,100,20"), dump)
		assert.is_false(Has(dump, "colors=0,0,1,"), dump)
	end)

	it("places status bar fill textures from the bar's value", function()
		scene.adapter.FillOf = function(node) return node.fillOf end
		local bar = scene.Node("StatusBar", frame, { points = { { all = true } }, bar = { min = 0, max = 4, value = 1 } })
		local fill = scene.Node("Texture", bar, { texture = { color = { 0, 1, 0, 1 } } })
		fill.fillOf = bar
		scene.Node("Texture", bar, {
			width = 4, height = 4, points = { { point = "LEFT", relativeTo = fill, relativePoint = "RIGHT" } },
			texture = { color = { 1, 0, 0, 1 } },
		})
		local dump = Render()
		assert.is_true(Has(dump, "pos=10,10,10,30,35,10,35,30 uv=0,0,0,1,1,0,1,1 colors=0,1,0,1/"), dump)
		assert.is_true(Has(dump, "pos=35,18,35,22,39,18,39,22 uv=0,0,0,1,1,0,1,1 colors=1,0,0,1/"), dump)
	end)

	it("draws models through the model hook, cropped to cover, with model alpha and desaturation", function()
		scene.adapter.Model = function(node) return node.model end
		local model = scene.Node("PlayerModel", frame, {
			points = { { all = true } }, alpha = 0.5, model = { unit = "target", zoom = 1, modelAlpha = 0.5, desaturation = 0.25 },
		})
		local asked
		local function Portrait(info)
			asked = info
			return { file = "Own\\Glow.tga", texCoords = { 0, 1, 0, 0.5 } }
		end
		local dump = Render(nil, { image = Image, model = Portrait })
		assert.equals(model.model, asked)
		assert.is_true(Has(dump, "uv=0,0.15,0,0.35,1,0.15,1,0.35 colors=1,1,1,0.25/"), dump)
		assert.is_true(Has(dump, "desaturation=0.25 image=Glow.png"), dump)
		assert.same({ left = 0, top = 12, width = 32, height = 8 },
			Paint.CoverRect({ left = 0, top = 0, width = 32, height = 32 }, { left = 0, top = 0, width = 100, height = 25 }))
	end)

	it("draws model art from a local file as is", function()
		scene.adapter.Model = function(node) return node.model end
		scene.Node("PlayerModel", frame, { points = { { all = true } }, model = { unit = "player" } })
		local function File(path)
			if path == "captures/Male-Human.png" then return "captures/Male-Human.png", 20, 20 end
		end
		local dump = Render(nil, { image = Image, file = File, model = function() return { path = "captures/Male-Human.png" } end })
		assert.is_true(Has(dump, "image=Male-Human.png"), dump)
		dump = Render(nil, { image = Image, model = function() return { path = "captures/Missing.png" } end })
		assert.is_true(Has(dump, PLACEHOLDER), dump)
	end)

	it("draws models without art as placeholders, and cleared models as nothing", function()
		scene.adapter.Model = function(node) return node.model end
		local model = scene.Node("PlayerModel", frame, { points = { { all = true } }, model = { unit = "focus" } })
		assert.is_true(Has(Render(nil, { image = Image, model = function() return "Interface\\Missing" end }), PLACEHOLDER))
		assert.is_true(Has(Render(), PLACEHOLDER))
		model.model = { displayId = 42 }
		assert.is_true(Has(Render(), PLACEHOLDER))
		model.model = { modelAlpha = 1 }
		assert.is_false(Has(Render(), PLACEHOLDER))
		model.model = { unit = "focus", modelAlpha = 0 }
		assert.is_false(Has(Render(), PLACEHOLDER))
		scene.adapter.Model = nil
		assert.is_true(Has(Render(), PLACEHOLDER))
	end)

	it("draws nothing for a texture whose file is empty, tinted or not", function()
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { file = "", vertexColor = { 1, 1, 1, 1 } } })
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { file = "" } })
		local _, _, rendered = Render()
		assert.equals(0, #rendered.quads)
	end)

	it("parses inline texture and atlas escapes into icon segments", function()
		local segments = Paint.Segments("5|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0|t |cffff0000x|r|A:Tick:14:20|a|Tbad", { 1, 1, 1, 1 })
		assert.same({ "5", { 1, 1, 1, 1 } }, segments[1])
		assert.same({ texture = { file = "Interface\\MoneyFrame\\UI-GoldIcon" }, x = 2, y = 0 }, segments[2].icon)
		assert.same({ " ", { 1, 1, 1, 1 } }, segments[3])
		assert.same({ "x", { 1, 0, 0, 1 } }, segments[4])
		assert.same({ texture = { atlas = "Tick" }, height = 14, width = 20, x = 0, y = 0 }, segments[5].icon)
		assert.same({ "|Tbad", { 1, 1, 1, 1 } }, segments[6])
		local cropped = Paint.InlineTexture("123:16:16:0:0:64:64:0:32:32:64:255:0:0")
		assert.equals("123", cropped.texture.file)
		assert.same({ 0, 0.5, 0.5, 1 }, cropped.texture.texCoords)
		assert.same({ 1, 0, 0, 1 }, cropped.texture.vertexColor)
	end)

	it("draws a font string as a placeholder without a font file", function()
		scene.Node("FontString", frame, { points = { { all = true } }, text = { text = "HP", size = 10 } })
		assert.is_true(Has(Render(), "pos=10,10,10,30,110,10,110,30 uv=0,0,0,1,1,0,1,1 " .. PLACEHOLDER))
	end)

	local font = SystemFont()
	if font then
		it("draws inline textures at the font size, inline with the text", function()
			scene.Node("FontString", frame, { points = { { all = true } },
				text = { text = "12|TOwn\\Glow.tga:0:0:2:0|t34|TInterface\\Missing:0|t", size = 10, justifyH = "LEFT" } })
			local _, _, rendered = Render(nil, { image = Image, fontFile = function() return font end })
			local glyphs, icons, placeholders = 0, {}, 0
			for _, quad in ipairs(rendered.quads) do
				if quad.glyph then glyphs = glyphs + 1 elseif quad.image then icons[#icons + 1] = quad else placeholders = placeholders + 1 end
			end
			assert.equals(4, glyphs)
			assert.equals(1, #icons)
			assert.equals("cache/Glow.png", icons[1].image)
			assert.equals(10, icons[1].pos[4] - icons[1].pos[2])
			assert.is_true(placeholders > 0)
		end)
	end

	it("draws red borders and green anchor points in debug mode", function()
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { color = { 1, 1, 1, 1 } } })
		local plain = Render()
		local dump = Render(nil, { debug = true })
		assert.is_false(Has(plain, "colors=1,0,0,0.8"), plain)
		assert.is_true(Has(dump, "pos=10,10,10,10.5,110,10,110,10.5 uv=0,0,0,1,1,0,1,1 colors=1,0,0,0.8/"), dump)
		assert.is_true(Has(dump, "pos=8.5,8.5,8.5,11.5,11.5,8.5,11.5,11.5 uv=0,0,0,1,1,0,1,1 colors=0,1,0,1/"), dump)
		assert.is_true(Has(dump, "pos=108.5,28.5,108.5,31.5,111.5,28.5,111.5,31.5 uv=0,0,0,1,1,0,1,1 colors=0,1,0,1/"), dump)
	end)

	it("renders the same scene to the same quad list", function()
		scene.Node("StatusBar", frame, { points = { { all = true } }, bar = { min = 0, max = 3, value = 1 } })
		scene.Node("FontString", frame, { points = { { point = "CENTER" } }, text = { text = "1/3" } })
		assert.equals(Render(), Render())
	end)
end)
