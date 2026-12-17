local Helpers = require("spec.mock.helpers")
local Mock, Loader = Helpers.Mock, Helpers.Loader
local Xml = require("wowmock.xml")

local TOC = "spec/fixtures/addon/XmlAddon/XmlAddon.toc"

describe("wowmock XML", function()
	local ns

	before_each(function()
		Mock.ClearExtensions()
		Mock.Extend("XmlAddon", { globals = { "XmlAddonBom", "XmlAddonEntries", "XmlAddonLog", "XmlAddon_OnEvent" } })
		Mock.Install()
		Loader.Skip({})
		ns = Loader.LoadToc(TOC, "XmlAddon")
	end)

	after_each(function()
		Mock.ClearExtensions()
	end)

	it("skips a UTF-8 byte order mark at the start of a file", function()
		assert.equals("loaded past the byte order mark", XmlAddonBom)
	end)

	it("parses elements, attributes, entities, CDATA and comments", function()
		local document = Xml.Parse([=[<?xml version="1.0"?>
<Ui><!-- <Frame name="Gone"/> -->
	<Frame name="A" virtual="true"><Scripts><OnLoad><![CDATA[if a < b then end]]></OnLoad></Scripts></Frame>
	<Texture file='x&amp;y'/>
</Ui>]=])
		local ui = document.children[1]
		assert.equals("Ui", ui.tag)
		assert.equals(2, #ui.children)
		assert.equals("A", ui.children[1].attributes.name)
		assert.equals("if a < b then end", ui.children[1].children[1].children[1].text)
		assert.equals("x&y", ui.children[2].attributes.file)
		assert.has_error(function() Xml.Parse("<Ui><Frame></Ui>", "broken.xml") end)
	end)

	it("creates the frames XML declares, with layout, key values and child frames", function()
		assert.equals(ns.entries, XmlAddonEntries)
		local frame = XmlAddonFrame
		assert.equals("Frame", frame:GetObjectType())
		assert.equals(UIParent, frame:GetParent())
		assert.same({ 200, 50 }, { frame:GetSize() })
		-- An anchor without a relative region is on the parent.
		assert.same({ "TOPLEFT", UIParent, "TOPLEFT", 10, -20 }, { frame:GetPoint(1) })
		assert.equals("panel", frame.kind)
		assert.equals(3, frame.limit)

		local button = XmlAddonFrameButton
		assert.equals(button, frame.Button)
		assert.equals(frame, button:GetParent())
		assert.is_false(button:IsShown())
		assert.same({ 40, 16 }, { button:GetSize() })
		assert.same({ "RIGHT", frame, "RIGHT", 0, 0 }, { button:GetPoint(1) })
		assert.equals(XmlAddonFrameButtonIcon, button.Icon)
		assert.equals("Interface\\Icons\\Sample", button.Icon:GetTexture())
		local text = button:GetFontString()
		assert.equals(XmlAddonFrameButtonText, text)
		assert.equals("Low", text:GetText())
		assert.same({ "LEFT", button.Icon, "RIGHT", 2, 0 }, { text:GetPoint(1) })
	end)

	it("runs template, child and parent OnLoad in the client's order, and wires handlers", function()
		assert.same({ "template OnLoad XmlAddonFrameButton", "child OnLoad", "parent OnLoad" }, XmlAddonEntries)
		XmlAddonFrameButton:RunScript("OnClick", "RightButton")
		assert.equals("RightButton", XmlAddonFrameButton.clicked)
		XmlAddonFrame:RegisterEvent("PLAYER_LOGIN")
		Mock.FireEvent("PLAYER_LOGIN")
		assert.equals("PLAYER_LOGIN", XmlAddonFrame.lastEvent)
	end)

	it("builds virtual templates into CreateFrame, then runs OnLoad", function()
		local made = CreateFrame("Button", "XmlMade", UIParent, "BackdropTemplate, XmlTextTemplate")
		assert.equals(XmlMadeIcon, made.Icon)
		assert.equals(XmlMadeText, made:GetFontString())
		assert.is_false(made:IsShown())
		assert.equals("template OnLoad XmlMade", XmlAddonEntries[#XmlAddonEntries])
		assert.has_no_error(function() made:SetBackdrop({ bgFile = "Interface\\Buttons\\WHITE8X8" }) end)
	end)

	it("answers mixin method reads on XML-built frames only from their own mixins", function()
		_G.XmlProbeMixin = { Probe = function() return "probe" end }
		Xml.Load(Xml.Parse([[<Ui>
	<Frame name="XmlProbeTemplate" virtual="true" mixin="XmlProbeMixin"/>
	<Frame name="XmlProbeChildTemplate" virtual="true" inherits="XmlProbeTemplate"/>
	<Frame name="XmlProbeHostTemplate" virtual="true" inherits="XmlProbeTemplate, HostOnlyTemplate"/>
</Ui>]]), "probe.xml", function() end)
		for _, template in ipairs({ "XmlProbeTemplate", "XmlProbeChildTemplate" }) do
			local frame = CreateFrame("Frame", nil, UIParent, template)
			assert.equals("probe", frame:Probe())
			assert.is_nil(frame.GetNineSlicePiece)
			assert.is_nil(frame.SetBackdrop)
			assert.equals("function", type(frame.SetPoint))
		end
		-- A template the mock does not know may bring any Blizzard mixin.
		for _, template in ipairs({ "XmlProbeHostTemplate", "XmlProbeTemplate, HostOnlyTemplate" }) do
			assert.equals("function", type(CreateFrame("Frame", nil, UIParent, template).SetBackdrop))
		end
		-- A host's Lua builder replacing an XML template brings no mixins itself.
		Mock.templates.XmlProbeTemplate = function() end
		assert.equals("function", type(CreateFrame("Frame", nil, UIParent, "XmlProbeChildTemplate").SetBackdrop))
		_G.XmlProbeMixin = nil
	end)

	it("builds virtual Texture and FontString templates into regions that inherit them", function()
		Xml.Load(Xml.Parse([[<Ui>
	<Texture name="XmlBaseTexture" file="Interface\Buttons\Base" alphaMode="ADD" horizTile="true" virtual="true">
		<Size x="12" y="22"/>
		<Anchors><Anchor point="TOPLEFT" x="2" y="-3"/></Anchors>
		<TexCoords left="0" right="0.5" top="0" bottom="0.25"/>
	</Texture>
	<Texture name="XmlTintTexture" inherits="XmlBaseTexture" virtual="true">
		<Color r="1" g="0.5" b="0" a="0.75"/>
	</Texture>
	<Texture name="XmlAtlasTexture" atlas="XmlProbeAtlas" virtual="true"/>
	<FontString name="XmlTextTemplateFS" inherits="GameFontHighlight" justifyH="LEFT" hidden="true" virtual="true">
		<Color r="0" g="1" b="0"/>
	</FontString>
	<Button name="XmlRegionFrame" parent="UIParent">
		<Layers>
			<Layer level="BORDER">
				<Texture parentKey="Tint" inherits="XmlTintTexture"/>
				<Texture parentKey="Own" inherits="XmlBaseTexture" file="Interface\Buttons\Own">
					<Size x="30" y="30"/>
				</Texture>
				<Texture parentKey="Atlas" inherits="XmlAtlasTexture"/>
				<FontString parentKey="Label" inherits="XmlTextTemplateFS" text="OKAY"/>
			</Layer>
		</Layers>
		<HighlightTexture inherits="XmlBaseTexture"/>
	</Button>
</Ui>]]), "regions.xml", function() end)
		local frame = XmlRegionFrame
		local tint = frame.Tint
		assert.is_nil(rawget(_G, "XmlBaseTexture"))
		assert.equals("BORDER", tint.__state.layer)
		assert.equals("Interface\\Buttons\\Base", tint:GetTexture())
		assert.equals("ADD", tint.__state.blendMode)
		assert.is_true(tint:GetHorizTile())
		assert.same({ 0, 0.5, 0, 0.25 }, tint.__state.texCoords)
		assert.same({ 12, 22 }, { tint:GetSize() })
		assert.same({ "TOPLEFT", frame, "TOPLEFT", 2, -3 }, { tint:GetPoint(1) })
		assert.same({ 1, 0.5, 0, 0.75 }, tint.__state.colorTexture)
		-- The region's own attributes and elements come after the template's.
		assert.equals("Interface\\Buttons\\Own", frame.Own:GetTexture())
		assert.same({ 30, 30 }, { frame.Own:GetSize() })
		assert.equals("XmlProbeAtlas", frame.Atlas.__state.atlas)
		assert.equals("Interface\\Buttons\\Base", frame:GetHighlightTexture():GetTexture())

		local label = frame.Label
		assert.equals("GameFontHighlight", label.__state.fontObject)
		assert.equals("Okay", label:GetText())
		assert.same({ "SetJustifyH", "LEFT" }, label.__calls[1])
		assert.same({ 0, 1, 0, 1 }, label.__state.textColor)
		assert.is_false(label:IsShown())

		-- Lua's CreateTexture and CreateFontString take the same templates.
		local made = frame:CreateTexture(nil, "ARTWORK", "XmlTintTexture")
		assert.equals("Interface\\Buttons\\Base", made:GetTexture())
		assert.same({ 1, 0.5, 0, 0.75 }, made.__state.colorTexture)
		local text = frame:CreateFontString(nil, "OVERLAY", "XmlTextTemplateFS")
		assert.equals("GameFontHighlight", text.__state.fontObject)
		assert.equals("GameFontNormal", frame:CreateFontString(nil, "OVERLAY", "GameFontNormal").__state.fontObject)
	end)

	it("makes intrinsic frames frame types, without a global frame of their name", function()
		_G.XmlIntrinsicMixin = {
			OnLoad_Intrinsic = function(self) self.intrinsicLoaded = true end,
			OnShow_Intrinsic = function(self) self.shows = (self.shows or 0) + 1 end,
		}
		Xml.Load(Xml.Parse([[<Ui>
	<Button name="XmlIntrinsicButton" mixin="XmlIntrinsicMixin" intrinsic="true">
		<Size x="20" y="10"/>
		<Scripts>
			<OnLoad method="OnLoad_Intrinsic"/>
			<OnShow method="OnShow_Intrinsic" intrinsicOrder="postcall"/>
		</Scripts>
	</Button>
	<XmlIntrinsicButton name="XmlIntrinsicTemplate" virtual="true">
		<Scripts>
			<OnLoad>self.ownLoadAfterIntrinsic = self.intrinsicLoaded</OnLoad>
			<OnShow>self.ownShow = true</OnShow>
		</Scripts>
	</XmlIntrinsicButton>
	<Frame name="XmlIntrinsicHost" parent="UIParent">
		<Frames>
			<XmlIntrinsicButton parentKey="Child" inherits="XmlIntrinsicTemplate"/>
		</Frames>
	</Frame>
</Ui>]]), "intrinsic.xml", function() end)
		assert.is_nil(rawget(_G, "XmlIntrinsicButton"))
		local button = CreateFrame("XmlIntrinsicButton", nil, UIParent)
		assert.equals("Button", button:GetObjectType())
		assert.is_true(button.intrinsicLoaded)
		assert.same({ 20, 10 }, { button:GetSize() })

		local child = XmlIntrinsicHost.Child
		assert.equals("Button", child:GetObjectType())
		assert.is_true(child.intrinsicLoaded)
		-- The intrinsic's handler without an intrinsicOrder runs before the template's own.
		assert.is_true(child.ownLoadAfterIntrinsic)
		-- A postcall intrinsic handler runs after the template's own.
		child:RunScript("OnShow")
		assert.is_true(child.ownShow)
		assert.equals(1, child.shows)
		_G.XmlIntrinsicMixin = nil
	end)

	it("loads what a ScopedModifier holds and applies <Mixins>, secure delegates last", function()
		_G.XmlPrivateMixin = {
			Touch = function(self) return issecure() end,
			OnLoad_Private = function(self) self.privateLoaded = true end,
		}
		_G.XmlInboundMixin = { Touch = XmlPrivateMixin.Touch, kind = "inbound" }
		Xml.Load(Xml.Parse([[<Ui>
	<ScopedModifier forbidden="true">
		<Frame name="XmlScopedTemplate" virtual="true">
			<Mixins>
				<Mixin key="XmlInboundMixin" source="secure" secureDelegates="true"/>
				<Mixin key="XmlPrivateMixin" source="secure"/>
			</Mixins>
			<Scripts><OnLoad method="OnLoad_Private"/></Scripts>
		</Frame>
	</ScopedModifier>
</Ui>]]), "scoped.xml", function() end)
		local frame = CreateFrame("Frame", nil, UIParent, "XmlScopedTemplate")
		assert.is_true(frame.privateLoaded)
		assert.equals("inbound", frame.kind)
		assert.is_false(XmlPrivateMixin.Touch(frame))
		assert.is_true(frame:Touch())
		_G.XmlPrivateMixin, _G.XmlInboundMixin = nil, nil
	end)

	it("styles Blizzard's UIPanelButtonTemplate and builds its intrinsic EventFrame, when present", function()
		if not Mock.regionTemplates.UIPanelButtonHighlightTexture then
			assert.is_nil(os.getenv("WUT_REQUIRE_CLIENT_SOURCE"), "run bash scripts/update-client-source.sh --sync")
			return
		end
		local button = CreateFrame("Button", "XmlPanelButton", UIParent, "UIPanelButtonTemplate")
		button:SetText(OKAY)
		assert.same({ 40, 22 }, { button:GetSize() })
		for _, key in ipairs({ "Left", "Middle", "Right" }) do
			assert.equals("Interface\\Buttons\\UI-Panel-Button-Up", button[key]:GetTexture())
		end
		local highlight = button:GetHighlightTexture()
		assert.equals("Interface\\Buttons\\UI-Panel-Button-Highlight", highlight:GetTexture())
		assert.equals("ADD", highlight.__state.blendMode)
		assert.same({ 0, 0.625, 0, 0.6875 }, highlight.__state.texCoords)
		local text = button:GetFontString()
		assert.equals("GameFontNormal", text.__state.fontObject)
		assert.same({ "CENTER", button, "CENTER", 0, 0 }, { text:GetPoint(1) })
		assert.equals(button, select(2, highlight:GetPoint(1)))
		assert.equals("Okay", text:GetText())
		assert.equals("Okay", button:GetText())
		-- Blizzard's OnDisable and the button's DisabledFont take over while disabled.
		button:Disable()
		assert.is_false(button:IsEnabled())
		assert.equals("GameFontDisable", text.__state.fontObject)
		assert.equals("Interface\\Buttons\\UI-Panel-Button-Disabled", button.Left:GetTexture())
		button:Enable()
		assert.equals("GameFontNormal", text.__state.fontObject)
		assert.equals("Interface\\Buttons\\UI-Panel-Button-Up", button.Left:GetTexture())

		local line = UIParent:CreateFontString(nil, "ARTWORK", "TooltipTextLeftTemplate")
		assert.equals("GameTooltipText", line.__state.fontObject)
		assert.is_false(line:IsShown())

		assert.is_nil(rawget(_G, "EventButton"))
		local frame = CreateFrame("EventFrame", nil, UIParent)
		assert.equals("EventFrame", frame:GetObjectType())
		assert.equals(EventFrameMixin.OnShow_Intrinsic, rawget(frame, "OnShow_Intrinsic"))
		local shown = 0
		frame:RegisterCallback("OnShow", function() shown = shown + 1 end, frame)
		frame:SetScript("OnShow", function() end)
		frame:Hide()
		frame:Show()
		assert.equals(1, shown)
		assert.equals("Button", CreateFrame("EventButton", nil, UIParent):GetObjectType())
	end)

	it("lets a host register Lua templates the same way", function()
		Mock.templates.HostTemplate = function(frame) frame.host = true end
		local frame = CreateFrame("Frame", nil, UIParent, "HostTemplate")
		assert.is_true(frame.host)
	end)
end)
