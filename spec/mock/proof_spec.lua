local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock
local Proof = require("wowproof")
local Raster = require("wowproof.raster")
local MockState = require("wowproof.adapters.mock_state")
local Scene = require("wowproof.scene")

describe("wowproof on wowmock", function()
	it("renders a frame built on the mock through the mock_state adapter", function()
		local ns = Helpers.LoadSample()
		local bar = ns.CreateBar(UIParent)
		local adapter = MockState({
			isSecret = Mock.IsSecret,
			reveal = function(value) return value.secretValue end,
			objects = function() return Mock.objects end,
			globals = _G,
		})
		assert.same({ min = 0, max = 100, value = 25, reverse = false, rotatesTexture = false, color = { 0, 1, 0, 1 },
			file = "Interface\\Buttons\\WHITE8X8" }, adapter.Bar(bar))
		local dir = io.popen("mktemp -d"):read("*l")
		local proof = Proof.New({ adapter = adapter, outDir = dir, png = false, backend = "svg", title = "wowmock" })
		local entry = proof:Snapshot(bar, "sample bar")
		local svg = Raster.Read(entry.svg)
		os.execute("rm -rf " .. Raster.Quote(dir))
		assert.is_not_nil(svg:find("<svg", 1, true))
		assert.is_not_nil(svg:find('width="30" height="16" fill="rgb(0,255,0)"', 1, true), svg)
	end)

	it("moves a SetTimerDuration bar with the mock clock", function()
		local bar = CreateFrame("StatusBar", nil, UIParent)
		local adapter = MockState({ objects = function() return Mock.objects end, globals = _G })
		local duration = C_DurationUtil.CreateDuration()
		duration:SetTimeFromStart(GetTime(), 4)
		bar:SetMinMaxValues(0, 1)
		bar:SetTimerDuration(duration, Enum.StatusBarInterpolation.Immediate, Enum.StatusBarTimerDirection.ElapsedTime)
		Mock.Advance(1)
		assert.same({ 0, 4 }, { bar:GetMinMaxValues() })
		assert.equals(1, bar:GetValue())
		local info = adapter.Bar(bar)
		assert.same({ 0, 4, 1 }, { info.min, info.max, info.value })
		bar:SetTimerDuration(duration, nil, Enum.StatusBarTimerDirection.RemainingTime)
		Mock.Advance(10)
		assert.equals(0, adapter.Bar(bar).value)
		duration:SetTimeFromStart(GetTime() - 1, 4)
		assert.equals(3, adapter.Bar(bar).value)
		bar:SetValue(0.5)
		assert.same({ 0, 1 }, { bar:GetMinMaxValues() })
		assert.equals(0.5, bar:GetValue())
	end)

	it("keeps a cooldown's state on the mock clock for the adapter", function()
		local adapter = MockState({ objects = function() return Mock.objects end, globals = _G })
		local icon = CreateFrame("Frame", nil, UIParent)
		local cooldown = CreateFrame("Cooldown", nil, icon, "CooldownFrameTemplate")
		assert.is_nil(adapter.Cooldown(icon))
		assert.same({ { all = true } }, adapter.Points(cooldown))
		cooldown:SetCooldown(GetTime() - 1, 4)
		local info = adapter.Cooldown(cooldown)
		assert.same({ GetTime() - 1, 4, 1, GetTime() }, { info.start, info.duration, info.modRate, info.now })
		assert.same({ true, false, false, false }, { info.drawSwipe, info.drawEdge, info.reverse, info.hideCountdownNumbers })
		assert.same({ 0, 0, 0, 0.64 }, info.swipeColor)
		assert.equals("Interface\\Cooldown\\UI-HUD-ActionBar-SecondaryCooldown", info.edgeTexture)

		cooldown:SetDrawSwipe(false)
		cooldown:SetDrawEdge(true)
		cooldown:SetReverse(true)
		cooldown:SetHideCountdownNumbers(true)
		cooldown:SetSwipeTexture("Interface\\Swipe", 1, 0, 0, 0.5)
		cooldown:SetEdgeScale(1.5)
		cooldown:SetCountdownFont("GameFontNormal")
		info = adapter.Cooldown(cooldown)
		assert.same({ false, true, true, true }, { info.drawSwipe, info.drawEdge, info.reverse, info.hideCountdownNumbers })
		assert.same({ 1, 0, 0, 0.5 }, info.swipeColor)
		assert.same({ "Interface\\Swipe", 1.5 }, { info.swipeTexture, info.edgeScale })
		assert.equals(GameFontNormal.__state.font[1], info.countdownFont[1])

		-- A paused cooldown shows the time it paused at; Resume goes on from there.
		local paused = GetTime()
		cooldown:Pause()
		Mock.Advance(2)
		assert.equals(paused, adapter.Cooldown(cooldown).now)
		cooldown:Resume()
		info = adapter.Cooldown(cooldown)
		assert.same({ paused + 1, GetTime() }, { info.start, info.now })

		cooldown:Clear()
		assert.is_nil(adapter.Cooldown(cooldown).start)
		assert.equals("Clear", cooldown.__calls[#cooldown.__calls][1])
	end)

	it("reads fill styles and texture rotation from the mock", function()
		local bar = CreateFrame("StatusBar", nil, UIParent)
		local adapter = MockState({ objects = function() return Mock.objects end, globals = _G })
		bar:SetFillStyle(Enum.StatusBarFillStyle.Center)
		bar:SetRotatesTexture(true)
		assert.equals("CENTER", adapter.Bar(bar).fillStyle)
		assert.is_true(adapter.Bar(bar).rotatesTexture)
		bar:SetFillStyle("REVERSE")
		assert.equals("REVERSE", adapter.Bar(bar).fillStyle)
	end)

	it("reads a texture's desaturation and lets SetGradient and SetVertexColor replace each other", function()
		local adapter = MockState({ objects = function() return Mock.objects end, globals = _G })
		local texture = CreateFrame("Frame", nil, UIParent):CreateTexture(nil, "ARTWORK")
		assert.same({ false, 0 }, { adapter.Texture(texture).desaturated, adapter.Texture(texture).desaturation })
		texture:SetDesaturated(true)
		assert.same({ true, 1 }, { adapter.Texture(texture).desaturated, adapter.Texture(texture).desaturation })
		texture:SetDesaturation(0.25)
		assert.equals(0.25, adapter.Texture(texture).desaturation)
		texture:SetDesaturated(false)
		assert.same({ false, 0 }, { adapter.Texture(texture).desaturated, adapter.Texture(texture).desaturation })
		texture:SetVertexColor(1, 0, 0, 1)
		texture:SetGradient("HORIZONTAL", CreateColor(1, 1, 1, 1), CreateColor(0, 0, 0, 1))
		assert.is_nil(adapter.Texture(texture).vertexColor)
		assert.equals("HORIZONTAL", adapter.Texture(texture).gradient.orientation)
		texture:SetVertexColor(0, 1, 0, 1)
		assert.is_nil(adapter.Texture(texture).gradient)
		assert.same({ 0, 1, 0, 1 }, adapter.Texture(texture).vertexColor)
	end)

	describe("mask textures", function()
		local adapter, frame, icon, mask

		before_each(function()
			Mock.Install()
			Mock.InstallUI()
			adapter = MockState({ objects = function() return Mock.objects end, globals = _G })
			frame = CreateFrame("Frame", nil, UIParent)
			frame:SetSize(16, 16)
			frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)
			icon = frame:CreateTexture(nil, "ARTWORK")
			icon:SetColorTexture(1, 1, 1, 1)
			icon:SetAllPoints(frame)
			mask = frame:CreateMaskTexture(nil, "ARTWORK")
			mask:SetTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask", "CLAMPTOBLACKADDITIVE", "CLAMPTOBLACKADDITIVE")
			mask:SetAllPoints(icon)
		end)

		it("keeps a texture's masks for the adapter", function()
			assert.equals("MaskTexture", mask:GetObjectType())
			icon:AddMaskTexture(mask)
			icon:AddMaskTexture(mask)
			assert.equals(1, icon:GetNumMaskTextures())
			assert.equals(mask, icon:GetMaskTexture(1))
			assert.same({ mask }, adapter.Masks(icon))
			assert.equals("CLAMPTOBLACKADDITIVE", adapter.Texture(mask).wrapH)
			assert.same({}, adapter.Gaps(icon))
			icon:RemoveMaskTexture(mask)
			assert.equals(0, icon:GetNumMaskTextures())
			assert.same({}, adapter.Masks(icon))
		end)

		it("builds XML masks and adds them to the textures <MaskedTextures> names", function()
			local Xml = require("wowmock.xml")
			Xml.Load(Xml.Parse([[<Ui>
	<MaskTexture name="XmlRoundMask" file="Interface\CharacterFrame\TempPortraitAlphaMask" hWrapMode="CLAMPTOBLACKADDITIVE" vWrapMode="CLAMPTOBLACKADDITIVE" virtual="true"/>
	<Frame name="XmlMaskFrame" parent="UIParent">
		<Size x="16" y="16"/>
		<Layers>
			<Layer level="ARTWORK">
				<MaskTexture parentKey="CircleMask" file="Interface\CharacterFrame\TempPortraitAlphaMask" hWrapMode="CLAMPTOBLACKADDITIVE" vWrapMode="CLAMPTOBLACKADDITIVE">
					<Anchors>
						<Anchor point="TOPLEFT" relativeKey="$parent.Icon" x="1" y="-1"/>
						<Anchor point="BOTTOMRIGHT" relativeKey="$parent.Icon"/>
					</Anchors>
					<MaskedTextures>
						<MaskedTexture childKey="Icon"/>
						<MaskedTexture childKey="Inner.Glow"/>
					</MaskedTextures>
				</MaskTexture>
				<Texture parentKey="Icon" setAllPoints="true"><Color r="1" g="1" b="1"/></Texture>
				<MaskTexture parentKey="AtlasMask" atlas="CircleMaskScalable" hWrapMode="CLAMP" vWrapMode="CLAMPTOWHITE"/>
				<MaskTexture parentKey="Inherited" inherits="XmlRoundMask" setAllPoints="true">
					<MaskedTextures><MaskedTexture childKey="Icon"/></MaskedTextures>
				</MaskTexture>
			</Layer>
		</Layers>
		<Frames>
			<Frame parentKey="Inner" setAllPoints="true">
				<Layers><Layer><Texture parentKey="Glow"/></Layer></Layers>
			</Frame>
		</Frames>
	</Frame>
</Ui>]]), "masks.xml", function() end)
			local xmlFrame = XmlMaskFrame
			local circle = xmlFrame.CircleMask
			assert.equals("MaskTexture", circle:GetObjectType())
			assert.equals("ARTWORK", circle.__state.layer)
			assert.same({ file = "Interface\\CharacterFrame\\TempPortraitAlphaMask",
				wrapH = "CLAMPTOBLACKADDITIVE", wrapV = "CLAMPTOBLACKADDITIVE" },
				{ file = adapter.Texture(circle).file, wrapH = adapter.Texture(circle).wrapH, wrapV = adapter.Texture(circle).wrapV })
			assert.same({ "TOPLEFT", xmlFrame.Icon, "TOPLEFT", 1, -1 }, { circle:GetPoint(1) })
			assert.same({ circle, xmlFrame.Inherited }, adapter.Masks(xmlFrame.Icon))
			assert.same({ circle }, adapter.Masks(xmlFrame.Inner.Glow))
			assert.same({ "CLAMP", "CLAMPTOWHITE" }, { adapter.Texture(xmlFrame.AtlasMask).wrapH, adapter.Texture(xmlFrame.AtlasMask).wrapV })
			assert.equals("CLAMPTOBLACKADDITIVE", adapter.Texture(xmlFrame.Inherited).wrapH)
			assert.equals("Interface\\CharacterFrame\\TempPortraitAlphaMask", xmlFrame.Inherited:GetTexture())
			-- Lua's CreateMaskTexture takes the same template.
			local made = xmlFrame:CreateMaskTexture(nil, "ARTWORK", "XmlRoundMask")
			assert.equals("CLAMPTOBLACKADDITIVE", adapter.Texture(made).wrapV)
		end)

		it("renders a masked texture round on the quad backend", function()
			local Layout = require("wowproof.layout")
			local Paint = require("wowproof.paint")
			local Quads = require("wowproof.quads")
			local Rasterize = require("wowproof.rasterize")
			icon:AddMaskTexture(mask)
			local scene = Paint.Render({
				adapter = adapter, root = frame, layout = Layout.New(adapter, { width = 400, height = 300 }),
				pad = 0, context = Quads.Context, background = "#000000",
			})
			assert.equals(1, #scene.quads)
			local rgba, width = Rasterize.Render(scene, 1)
			assert.equals(0, rgba:byte(1))
			assert.equals(255, rgba:byte((8 * width + 8) * 4 + 1))
		end)
	end)

	describe("the minimap's mask", function()
		local adapter

		before_each(function()
			Mock.Install()
			Mock.InstallUI()
			adapter = MockState({ objects = function() return Mock.objects end, globals = _G })
			Minimap:SetSize(40, 40)
			Minimap:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)
		end)

		-- The Minimap on the quad backend, with a child button at its corner.
		local function Render()
			local Layout = require("wowproof.layout")
			local Paint = require("wowproof.paint")
			local Quads = require("wowproof.quads")
			local Rasterize = require("wowproof.rasterize")
			local button = CreateFrame("Frame", nil, Minimap)
			button:SetSize(4, 4)
			button:SetPoint("TOPLEFT", Minimap, "TOPLEFT", 0, 0)
			local icon = button:CreateTexture(nil, "ARTWORK")
			icon:SetColorTexture(1, 0, 0, 1)
			icon:SetAllPoints(button)
			local scene = Paint.Render({
				adapter = adapter, root = Minimap, layout = Layout.New(adapter, { width = 400, height = 300 }),
				pad = 0, context = Quads.Context, background = "#000000",
			})
			local rgba, width = Rasterize.Render(scene, 1)
			return function(x, y) return rgba:byte((y * width + x) * 4 + 1, (y * width + x) * 4 + 3) end
		end

		it("keeps the mask file, round by default like the client", function()
			assert.equals("Minimap", Minimap:GetObjectType())
			assert.is_true(Minimap:IsObjectType("Frame"))
			assert.equals(Scene.MINIMAP_MASK, adapter.Minimap(Minimap).mask)
			Minimap:SetMaskTexture("Interface\\Buttons\\WHITE8X8")
			assert.equals("Interface\\Buttons\\WHITE8X8", adapter.Minimap(Minimap).mask)
			assert.is_nil(adapter.Minimap(UIParent))
		end)

		it("draws the map round through TempPortraitAlphaMask", function()
			Minimap:SetMaskTexture("Interface\\CharacterFrame\\TempPortraitAlphaMask")
			local Pixel = Render()
			local Paint = require("wowproof.paint")
			assert.equals(math.floor(Paint.MINIMAP_COLOR[1] * 255 + 0.5), (Pixel(20, 20)))
			-- Outside the circle the map is gone, but the child button stays whole.
			assert.same({ 0, 0, 0 }, { Pixel(36, 36) })
			assert.same({ 255, 0, 0 }, { Pixel(1, 1) })
		end)

		it("draws the map square through a solid file", function()
			Minimap:SetMaskTexture("Interface\\Buttons\\WHITE8X8")
			local Pixel = Render()
			local Paint = require("wowproof.paint")
			assert.equals(math.floor(Paint.MINIMAP_COLOR[1] * 255 + 0.5), (Pixel(36, 36)))
			assert.equals(math.floor(Paint.MINIMAP_COLOR[1] * 255 + 0.5), (Pixel(20, 20)))
		end)
	end)

	describe("rotation and lines", function()
		local adapter, frame

		before_each(function()
			Mock.Install()
			Mock.InstallUI()
			adapter = MockState({ objects = function() return Mock.objects end, globals = _G })
			frame = CreateFrame("Frame", nil, UIParent)
			frame:SetSize(20, 20)
			frame:SetPoint("TOPLEFT", UIParent, "TOPLEFT", 0, 0)
		end)

		local function Render()
			local Layout = require("wowproof.layout")
			local Paint = require("wowproof.paint")
			local Quads = require("wowproof.quads")
			return Paint.Render({
				adapter = adapter, root = frame, layout = Layout.New(adapter, { width = 400, height = 300 }),
				pad = 0, context = Quads.Context, background = "#000000",
			})
		end

		it("keeps a texture's rotation and its point for the adapter", function()
			local arrow = frame:CreateTexture(nil, "ARTWORK")
			assert.equals(0, (arrow:GetRotation()))
			arrow:SetRotation(math.pi / 2, { x = 0.25, y = 1 })
			assert.equals(math.pi / 2, (arrow:GetRotation()))
			assert.equals(math.pi / 2, adapter.Texture(arrow).rotation)
			assert.same({ x = 0.25, y = 1 }, adapter.Texture(arrow).rotationPoint)
			assert.same({}, adapter.Gaps(arrow))
		end)

		it("keeps a line's ends and thickness for the adapter", function()
			local line = frame:CreateLine(nil, "ARTWORK")
			assert.equals(1, line:GetThickness())
			assert.is_nil(adapter.Line(line).startPoint)
			line:SetStartPoint("TOPLEFT", frame, 2, -10)
			line:SetEndPoint("TOPLEFT", nil, 18, -10)
			line:SetThickness(2)
			line:SetColorTexture(1, 0, 0, 1)
			assert.same({ "TOPLEFT", frame, 2, -10 }, { line:GetStartPoint() })
			assert.same({ "TOPLEFT", frame, 18, -10 }, { line:GetEndPoint() })
			assert.same({
				startPoint = { point = "TOPLEFT", relativeTo = frame, x = 2, y = -10 },
				endPoint = { point = "TOPLEFT", x = 18, y = -10 },
				thickness = 2,
			}, adapter.Line(line))
			assert.same({}, adapter.Gaps(line))
			assert.is_nil(adapter.Line(frame))
			line:ClearAllPoints()
			assert.is_nil(line:GetStartPoint())
		end)

		it("renders a line between its ends on the quad backend", function()
			local Rasterize = require("wowproof.rasterize")
			local line = frame:CreateLine(nil, "ARTWORK")
			line:SetStartPoint("TOPLEFT", frame, 2, -10)
			line:SetEndPoint("TOPLEFT", frame, 18, -10)
			line:SetThickness(2)
			line:SetColorTexture(1, 0, 0, 1)
			local scene = Render()
			assert.equals(1, #scene.quads)
			assert.same({ 2, 9, 2, 11, 18, 9, 18, 11 }, scene.quads[1].pos)
			local rgba, width = Rasterize.Render(scene, 1)
			local function Red(x, y) return rgba:byte((y * width + x) * 4 + 1) end
			assert.equals(255, Red(10, 9))
			assert.equals(255, Red(10, 10))
			assert.equals(0, Red(10, 8))
			assert.equals(0, Red(1, 10))
		end)
	end)

	it("reads a font string's shadow and the named colours of |cn codes", function()
		local adapter = MockState({ objects = function() return Mock.objects end, globals = _G })
		local text = UIParent:CreateFontString(nil, "ARTWORK", "GameFontNormal")
		assert.same({ x = 1, y = -1, color = { 0, 0, 0, 1 } }, adapter.Text(text).shadow)
		text:SetShadowOffset(0, 0)
		assert.same({ x = 0, y = 0, color = { 0, 0, 0, 1 } }, adapter.Text(text).shadow)
		assert.is_nil(adapter.Text(UIParent:CreateFontString(nil, "ARTWORK", "GameTooltipText")).shadow)
		assert.same({ 1, 210 / 255, 0, 1 }, adapter.NamedColor("NORMAL_FONT_COLOR"))
		assert.is_nil(adapter.NamedColor("NOT_A_COLOR"))
	end)
end)
