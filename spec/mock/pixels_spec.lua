local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock
local MockState = require("wowproof.adapters.mock_state")
local Layout = require("wowproof.layout")
local Paint = require("wowproof.paint")
local Quads = require("wowproof.quads")
local Proof = require("wowproof")

local SystemFont = require("wowproof.spec.system_font")

describe("wowproof pixels and small widgets on wowmock", function()
	local adapter, frame

	before_each(function()
		Mock.Install()
		Mock.InstallUI()
		adapter = MockState({ objects = function() return Mock.objects end, globals = _G })
		frame = CreateFrame("Frame", nil, UIParent)
		frame:SetSize(40, 40)
		frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)
	end)

	-- The quad list of `root`, after the adapter settles, at `scale` device
	-- pixels per unit (1 by default).
	local function Render(root, options)
		options = options or {}
		local layout = Layout.New(adapter, options.screen or { width = 400, height = 300 })
		adapter.Settle(layout)
		return Paint.Render({
			adapter = adapter, root = root or frame, layout = layout, pad = 0, scale = options.scale,
			context = Quads.Context, background = "#000000", image = options.image, atlas = options.atlas,
			fontFile = options.fontFile,
		}).quads
	end

	local function OnPixels(pos, scale)
		for _, value in ipairs(pos) do
			if math.abs(value * scale - math.floor(value * scale + 0.5)) > 1e-6 then return false end
		end
		return true
	end

	describe("pixel snapping", function()
		it("snaps texture edges to device pixels of a display at its UI scale, unless the region opts out", function()
			local dir = io.popen("mktemp -d"):read("*l")
			local proof = Proof.New({ adapter = adapter, outDir = dir, display = { width = 2560, height = 1440 } })
			os.execute("rm -rf '" .. dir .. "'")
			assert.equals(1440 / 768, proof.scale)
			assert.same({ width = 2560 / 1.875, height = 768 }, proof.screen)

			UIParent:SetScale(0.64)
			frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 1, -1)
			local border = frame:CreateTexture(nil, "BORDER")
			border:SetColorTexture(1, 1, 1, 1)
			border:SetPoint("TOPLEFT", 1, -1)
			border:SetSize(10, 1)
			assert.is_true(border:IsSnappingToPixelGrid())
			-- 2 units at 0.64 are 2.4 device pixels: the left edge lands on pixel 2.
			local quads = proof:Render(frame).quads
			assert.is_true(OnPixels(quads[1].pos, proof.scale))
			assert.is_true(math.abs(quads[1].pos[1] * proof.scale - 2) < 1e-6)

			border:SetSnapToPixelGrid(false)
			assert.is_false(border:IsSnappingToPixelGrid())
			quads = proof:Render(frame).quads
			assert.is_false(OnPixels(quads[1].pos, proof.scale))
			assert.same({}, adapter.Gaps(border))
		end)

		it("starts the view on a device pixel", function()
			frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 10.3, -10.3)
			local texture = frame:CreateTexture(nil, "ARTWORK")
			texture:SetColorTexture(1, 0, 0, 1)
			texture:SetAllPoints()
			local layout = Layout.New(adapter, { width = 400, height = 300 })
			local scene = Paint.Render({ adapter = adapter, root = frame, layout = layout, pad = 3, scale = 2, context = Quads.Context })
			assert.same({ 7, 7 }, { scene.view.left, scene.view.top })
			assert.same({ 10.5, 10.5, 10.5, 50.5, 50.5, 10.5, 50.5, 50.5 }, scene.quads[1].pos)
		end)
	end)

	describe("effective scale", function()
		it("honours SetIgnoreParentScale in GetEffectiveScale and the layout", function()
			frame:SetScale(2)
			local child = CreateFrame("Frame", nil, frame)
			child:SetScale(0.5)
			child:SetSize(10, 10)
			child:SetPoint("TOPLEFT", 4, 0)
			assert.equals(1, child:GetEffectiveScale())
			child:SetIgnoreParentScale(true)
			assert.is_true(child:IsIgnoringParentScale())
			assert.equals(0.5, child:GetEffectiveScale())
			local layout = Layout.New(adapter, { width = 400, height = 300 })
			assert.equals(0.5, layout:Scale(child))
			assert.same({ left = 2, top = 0, width = 5, height = 5 }, layout:Rect(child))
			assert.same({}, adapter.Gaps(child))
		end)
	end)

	describe("textures", function()
		it("sizes a texture to its atlas with SetAtlas(name, true) and takes its tiling", function()
			Mock.atlasInfo["Spec-Edge"] = { width = 24, height = 12, tilesH = true }
			local texture = frame:CreateTexture(nil, "ARTWORK")
			texture:SetAtlas("Spec-Edge")
			assert.same({ 0, 0 }, { texture:GetSize() })
			assert.is_true(texture:GetHorizTile())
			assert.is_false(texture:GetVertTile())
			texture:SetAtlas("Spec-Edge", true)
			assert.same({ 24, 12 }, { texture:GetSize() })
			local unknown = frame:CreateTexture(nil, "ARTWORK")
			unknown:SetAtlas("Spec-Unknown", true)
			assert.same({ 0, 0 }, { unknown:GetSize() })
		end)

		it("keeps the sublevel of CreateTexture and CreateLine and paints by it", function()
			local top = frame:CreateTexture(nil, "ARTWORK", nil, 3)
			local bottom = frame:CreateTexture(nil, "ARTWORK", nil, -2)
			local line = frame:CreateLine(nil, "OVERLAY", nil, 1)
			assert.same({ "ARTWORK", 3 }, { adapter.Layer(top) })
			assert.same({ "ARTWORK", -2 }, { adapter.Layer(bottom) })
			assert.same({ "OVERLAY", 1 }, { adapter.Layer(line) })
			top:SetColorTexture(1, 0, 0, 1)
			top:SetAllPoints()
			bottom:SetColorTexture(0, 0, 1, 1)
			bottom:SetAllPoints()
			local quads = Render()
			assert.same({ { 0, 0, 1, 1 }, { 1, 0, 0, 1 } }, { quads[1].colors[1], quads[2].colors[1] })
		end)

		it("tiles SetHorizTile and SetVertTile textures at one texel per unit, and tiling atlases", function()
			local texture = frame:CreateTexture(nil, "ARTWORK")
			texture:SetTexture("Interface\\Spec\\Stripe")
			texture:SetPoint("TOPLEFT")
			texture:SetSize(32, 16)
			texture:SetHorizTile(true)
			local image = function() return "Stripe.png", 8, 8 end
			local quad = Render(frame, { image = image })[1]
			assert.same({ 0, 0, 0, 1, 4, 0, 4, 1 }, quad.uv)
			assert.is_true(quad.wrap)
			texture:SetVertTile(true)
			assert.same({ 0, 0, 0, 2, 4, 0, 4, 2 }, Render(frame, { image = image })[1].uv)
			frame:SetScale(2)
			assert.same({ 0, 0, 0, 2, 4, 0, 4, 2 }, Render(frame, { image = image })[1].uv)

			-- An atlas that tiles in the proof's atlas table tiles without SetHorizTile.
			frame:SetScale(1)
			local edge = frame:CreateTexture(nil, "ARTWORK")
			edge:SetAtlas("Spec-Unknown-Edge")
			edge:SetPoint("TOPLEFT")
			edge:SetSize(40, 4)
			texture:Hide()
			local atlas = function() return "Edge.png", 16, 4, { left = 0, right = 1, top = 0, bottom = 1 }, { h = true, v = false } end
			assert.same({ 0, 0, 0, 1, 2.5, 0, 2.5, 1 }, Render(frame, { atlas = atlas })[1].uv)
			edge:SetHorizTile(false)
			assert.same({ 0, 0, 0, 1, 1, 0, 1, 1 }, Render(frame, { atlas = atlas })[1].uv)
			assert.same({}, adapter.Gaps(texture))
		end)

		it("scales nine-slice margins with the region and tiles them in the Tiled slice mode", function()
			local texture = frame:CreateTexture(nil, "ARTWORK")
			texture:SetTexture("Interface\\Spec\\Panel")
			texture:SetAllPoints()
			texture:SetTextureSliceMargins(4, 4, 4, 4)
			local image = function() return "Panel.png", 16, 16 end
			frame:SetScale(2)
			local quads = Render(frame, { image = image })
			assert.equals(9, #quads)
			-- The top left corner is 4 texels at scale 2: 8 units.
			assert.same({ 0, 0, 0, 8, 8, 0, 8, 8 }, quads[1].pos)

			frame:SetScale(1)
			texture:SetTextureSliceMode(Enum.UITextureSliceMode.Tiled)
			assert.equals("TILED", adapter.Texture(texture).sliceMode)
			-- 40 units less two 4-unit corners leave 32: four 8-texel middles per axis.
			quads = Render(frame, { image = image })
			assert.equals(36, #quads)
			assert.same({ 4, 0, 4, 4, 12, 0, 12, 4 }, quads[2].pos)
		end)

		it("draws a Blizzard NineSlice layout's corner and edge atlases from the pinned atlas table", function()
			frame:SetSize(300, 200)
			NineSliceUtil.ApplyLayoutByName(frame, "ButtonFrameTemplateNoPortrait")
			assert.same({ 75, 75 }, { frame.TopLeftCorner:GetSize() })
			local atlas = function(name)
				local info = C_Texture.GetAtlasInfo(name)
				return info.elementName .. ".png", info.width, info.height,
					{ left = info.leftTexCoord, right = info.rightTexCoord, top = info.topTexCoord, bottom = info.bottomTexCoord },
					{ h = info.tilesHorizontally, v = info.tilesVertically }
			end
			local drawn = {}
			for _, quad in ipairs(Render(frame, { atlas = atlas })) do drawn[quad.image] = true end
			assert.same({
				["UI-Frame-Metal-CornerTopLeft.png"] = true, ["UI-Frame-Metal-CornerTopRight.png"] = true,
				["UI-Frame-Metal-CornerBottomLeft.png"] = true, ["UI-Frame-Metal-CornerBottomRight.png"] = true,
				["_UI-Frame-Metal-EdgeTop.png"] = true, ["_UI-Frame-Metal-EdgeBottom.png"] = true,
				["!UI-Frame-Metal-EdgeLeft.png"] = true, ["!UI-Frame-Metal-EdgeRight.png"] = true,
			}, drawn)
			assert.same({}, adapter.Gaps(frame.TopEdge))
		end)
	end)

	describe("frames", function()
		it("paints the HIGHLIGHT layer only while a scenario hovers its frame or a button locks it", function()
			local button = CreateFrame("Button", nil, frame)
			button:SetAllPoints()
			button:SetHighlightTexture("Interface\\Buttons\\WHITE8X8")
			local entered = 0
			button:SetScript("OnEnter", function() entered = entered + 1 end)
			assert.equals(0, #Render())
			assert.is_false(button:IsMouseOver())
			Mock.SetHovered(button)
			assert.is_true(button:IsMouseOver())
			assert.equals(1, entered)
			assert.equals(1, #Render())
			Mock.SetHovered(button, false)
			assert.equals(0, #Render())
			button:LockHighlight()
			assert.equals(1, #Render())
		end)

		it("clips a scroll frame's child without SetClipsChildren", function()
			local scroll = CreateFrame("ScrollFrame", nil, frame)
			scroll:SetAllPoints()
			local child = CreateFrame("Frame")
			child:SetSize(40, 100)
			scroll:SetScrollChild(child)
			local texture = child:CreateTexture(nil, "ARTWORK")
			texture:SetColorTexture(1, 1, 1, 1)
			texture:SetAllPoints()
			assert.is_true(adapter.ClipsChildren(scroll))
			assert.same({ left = 0, top = 0, width = 40, height = 40 }, Render()[1].clip)
		end)

		it("resolves backdrop edges for the layout's size without a host settle hook", function()
			local panel = CreateFrame("Frame", nil, frame, "BackdropTemplate")
			panel:SetAllPoints()
			panel:SetBackdrop({ edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border", edgeSize = 8 })
			-- Anchored on all sides, the panel already reports the layout's size.
			assert.equals(40 / 8 - 2 - 0.0625, panel.TopEdge.__state.texCoords[2])
			Render(panel)
			-- 40 units over 8-unit edges repeat 40 / 8 - 2 - 0.0625 times.
			assert.equals(40 / 8 - 2 - 0.0625, panel.TopEdge.__state.texCoords[2])
		end)

		it("keeps mouse state and still records the calls", function()
			assert.is_false(frame:IsMouseEnabled())
			frame:EnableMouse(true)
			assert.same({ true, true, true }, { frame:IsMouseEnabled(), frame:IsMouseClickEnabled(), frame:IsMouseMotionEnabled() })
			frame:SetMouseClickEnabled(false)
			assert.same({ true, false }, { frame:IsMouseEnabled(), frame:IsMouseClickEnabled() })
			frame:EnableMouse(false)
			assert.is_false(frame:IsMouseEnabled())
			frame:EnableMouseMotion(true)
			assert.is_true(frame:IsMouseMotionEnabled())
			assert.is_false(frame:IsMouseWheelEnabled())
			frame:EnableMouseWheel(true)
			assert.is_true(frame:IsMouseWheelEnabled())
			assert.same({ "EnableMouseWheel", true }, frame.__calls[#frame.__calls])
			assert.same({ "EnableMouse", false }, frame.__calls[#frame.__calls - 2])
			assert.same({}, adapter.Gaps(frame))
		end)

		it("still records the setters it implemented later", function()
			local texture = frame:CreateTexture(nil, "ARTWORK")
			texture:SetDrawLayer("BORDER", 1)
			assert.same({ "BORDER", 1 }, { texture:GetDrawLayer() })
			assert.same({ "SetDrawLayer", "BORDER", 1 }, texture.__calls[#texture.__calls])
			frame:SetID(3)
			assert.same({ "SetID", 3 }, frame.__calls[#frame.__calls])
			local text = frame:CreateFontString(nil, "ARTWORK", "GameFontNormal")
			text:SetTextToFit("Go")
			assert.same({ "SetTextToFit", "Go" }, text.__calls[#text.__calls])
			Minimap:SetMaskTexture("Interface\\Buttons\\WHITE8X8")
			assert.same({ "SetMaskTexture", "Interface\\Buttons\\WHITE8X8" }, Minimap.__calls[#Minimap.__calls])
		end)
	end)

	describe("widgets on the quad backend", function()
		it("places a slider's thumb at its value", function()
			local slider = CreateFrame("Slider", nil, frame)
			slider:SetSize(100, 20)
			slider:SetPoint("TOPLEFT")
			slider:SetMinMaxValues(0, 10)
			slider:SetValue(5)
			slider:SetThumbTexture("Interface\\Buttons\\WHITE8X8")
			slider:GetThumbTexture():SetSize(10, 20)
			assert.same({ 45, 0, 45, 20, 55, 0, 55, 20 }, Render(slider)[1].pos)
			slider:SetOrientation("HORIZONTAL")
			slider:SetValue(10)
			assert.same({ 90, 0, 90, 20, 100, 0, 100, 20 }, Render(slider)[1].pos)
			-- A vertical slider runs from the top; a thumb without a size is square across.
			slider:SetOrientation("VERTICAL")
			slider:SetSize(20, 100)
			slider:SetValue(0)
			slider:GetThumbTexture():SetSize(0, 0)
			assert.same({ 0, 0, 0, 20, 20, 0, 20, 20 }, Render(slider)[1].pos)
			assert.same({}, adapter.Gaps(slider))
		end)

		it("draws an edit box's text inside its insets", function()
			local font = SystemFont()
			if not font then return end
			local edit = CreateFrame("EditBox", nil, frame)
			edit:SetSize(120, 20)
			edit:SetPoint("TOPLEFT")
			edit:SetFont("Fonts\\FRIZQT__.TTF", 12, "")
			edit:SetTextInsets(6, 6, 0, 0)
			edit:SetText("Hello")
			assert.same({ 6, 6, 0, 0 }, { edit:GetTextInsets() })
			local text = adapter.Text(edit)
			assert.same({ "Hello", "LEFT", "MIDDLE", false }, { text.text, text.justifyH, text.justifyV, text.wordWrap })
			local quads = Render(edit, { fontFile = function() return font end })
			assert.is_true(#quads >= 5)
			local left = math.huge
			for _, quad in ipairs(quads) do
				assert.is_true(quad.glyph)
				left = math.min(left, quad.pos[1])
			end
			assert.is_true(left >= 6 and left < 8)
			assert.same({}, adapter.Gaps(edit))
		end)

		it("draws a tooltip's text above its NineSlice, which uses the tooltip's level", function()
			local font = SystemFont()
			if not font then return end
			local tooltip = CreateFrame("GameTooltip", nil, UIParent, "GameTooltipTemplate")
			tooltip:SetOwner(UIParent, "ANCHOR_NONE")
			tooltip:SetPoint("TOPLEFT")
			tooltip:SetText("Title", 1, 1, 1)
			tooltip:AddLine("Line")
			tooltip:Show()
			local quads = Render(tooltip, { fontFile = function() return font end })
			local lastPanel, firstGlyph = 0, math.huge
			for index, quad in ipairs(quads) do
				if quad.glyph then firstGlyph = math.min(firstGlyph, index) else lastPanel = index end
			end
			assert.is_true(lastPanel > 0 and firstGlyph < math.huge)
			assert.is_true(lastPanel < firstGlyph)
		end)
	end)
end)
