local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock

--[[
Generic client behaviour Socialite (Ace3, Titan Panel) needed and first
worked around in its own mock. The XML comment gap is in loader_spec.
]]
describe("wowmock client gaps", function()
	before_each(function()
		Mock.ClearExtensions()
		Mock.Install()
		Mock.InstallUI()
	end)

	it("answers IsObjectType for the whole widget hierarchy", function()
		local frame = CreateFrame("Frame", nil, UIParent)
		local button = CreateFrame("Button", nil, UIParent)
		local texture = frame:CreateTexture()
		for _, t in ipairs({ "Frame", "Region", "ScriptRegion", "Object" }) do
			assert.is_true(frame:IsObjectType(t), "Frame is a " .. t)
			assert.is_true(button:IsObjectType(t), "Button is a " .. t)
		end
		assert.is_true(button:IsObjectType("Button"))
		for _, t in ipairs({ "Texture", "TextureBase", "Region", "ScriptRegion", "Object" }) do
			assert.is_true(texture:IsObjectType(t), "Texture is a " .. t)
		end
		assert.is_false(frame:IsObjectType("Button"))
		assert.is_false(texture:IsObjectType("Frame"))
		assert.is_true(frame:CreateAnimationGroup():IsObjectType("Object"))
	end)

	it("returns nil for unknown lowercase fields", function()
		local frame = CreateFrame("Frame", nil, UIParent)
		assert.is_nil(frame.anchor)
		assert.same({}, frame.anchor or {})
		frame.anchor = "TOP"
		assert.equals("TOP", frame.anchor)
		assert.equals("function", type(frame.SetClampedToScreen))
	end)

	it("keeps button texture slots", function()
		local button = CreateFrame("Button", nil, UIParent)
		for _, slot in ipairs({ "Normal", "Pushed", "Highlight", "Disabled" }) do
			assert.is_nil(button["Get" .. slot .. "Texture"](button))
			button["Set" .. slot .. "Texture"](button, "Interface\\Buttons\\" .. slot)
			local texture = button["Get" .. slot .. "Texture"](button)
			assert.is_true(texture:IsObjectType("Texture"))
			assert.equals("Interface\\Buttons\\" .. slot, texture:GetTexture())
			assert.equals(button, texture:GetParent())
			button["Set" .. slot .. "Texture"](button, "Interface\\Buttons\\Other")
			assert.equals(texture, button["Get" .. slot .. "Texture"](button))
			button["Clear" .. slot .. "Texture"](button)
			assert.is_nil(button["Get" .. slot .. "Texture"](button))
		end
		local own = button:CreateTexture()
		button:SetHighlightTexture(own)
		assert.equals(own, button:GetHighlightTexture())
		local frame = CreateFrame("Frame", nil, UIParent)
		assert.has_error(function() frame:SetNormalTexture("x") end)
	end)

	it("provides the client's Lua aliases and string helpers", function()
		assert.equals("07", format("%02d", 7))
		assert.equals(2, floor(2.7))
		local list = { 1, 2, 3 }
		assert.equals(3, tremove(list))
		assert.equals("bc", strsub("abc", 2))
		assert.equals("ABC", strupper("abc"))
		assert.same({ "a", "b", "c" }, { strsplit(",", "a,b,c") })
		assert.same({ "a", "b", "c d" }, { strsplit(" ,", "a b,c d", 3) })
		assert.same({ "a", "", "b" }, { strsplit("-", "a--b") })
		assert.equals("a, b, c", strjoin(", ", "a", "b", "c"))
		assert.equals("ab1", strconcat("a", "b", 1))
		assert.same({ "1", "nil", "true" }, { tostringall(1, nil, true) })
	end)

	it("hooks functions after the original with hooksecurefunc", function()
		local calls = {}
		_G.GapsProbe = function(value) calls[#calls + 1] = "original " .. value; return value * 2, nil, "x" end
		hooksecurefunc("GapsProbe", function(value) calls[#calls + 1] = "hook " .. value end)
		assert.same({ 6, nil, "x" }, { GapsProbe(3) })
		assert.same({ "original 3", "hook 3" }, calls)
		_G.GapsProbe = nil

		local frame = CreateFrame("Frame", nil, UIParent)
		local hooked
		hooksecurefunc(frame, "Show", function(self) hooked = self end)
		frame:Show()
		assert.equals(frame, hooked)
		assert.is_true(frame:IsShown())
	end)

	it("calls through securecall and records PlaySound and the cursor", function()
		assert.equals(3, securecall(function(a, b) return a + b end, 1, 2))
		assert.equals("enUS", securecall("GetLocale"))
		assert.is_true(PlaySound(856, "Master"))
		assert.same({ { 856, "Master" } }, Mock.sounds)
		assert.same({ 0, 0 }, { GetCursorPosition() })
		Mock.cursor = { x = 10, y = 20 }
		assert.same({ 10, 20 }, { GetCursorPosition() })
	end)

	it("defines the default fonts, font colours and WorldFrame", function()
		for _, name in ipairs({ "GameFontNormal", "GameFontNormalSmall", "GameFontNormalLarge", "GameFontHighlight",
			"GameFontHighlightSmall", "GameFontHighlightLarge", "GameFontDisable", "GameFontDisableSmall" }) do
			assert.is_true(_G[name]:IsObjectType("Font"), name)
			assert.is_not_nil(_G[name]:GetFont(), name)
		end
		assert.same({ 1, 210 / 255, 0 }, { NORMAL_FONT_COLOR:GetRGB() })
		assert.same({ 1, 1, 1 }, { HIGHLIGHT_FONT_COLOR:GetRGB() })
		assert.equals("|cffffd200Hi|r", NORMAL_FONT_COLOR_CODE .. "Hi" .. FONT_COLOR_CODE_CLOSE)
		assert.equals("|cffffd200Hi|r", NORMAL_FONT_COLOR:WrapTextInColorCode("Hi"))
		assert.equals("|cffffffff", HIGHLIGHT_FONT_COLOR_CODE)
		assert.is_true(WorldFrame:IsObjectType("Frame"))
	end)
end)

describe("wowmock gaps from loading Titan Panel", function()
	before_each(function()
		Mock.ClearExtensions()
		Mock.Install()
	end)

	it("derives screen geometry from the anchors", function()
		local frame = CreateFrame("Frame", nil, UIParent)
		assert.is_nil(frame:GetLeft())
		frame:SetSize(100, 40)
		frame:SetPoint("CENTER", UIParent, "CENTER", 10, 0)
		assert.same({ 920, 520, 100, 40 }, { frame:GetRect() })
		assert.equals(920, frame:GetLeft())
		assert.equals(1020, frame:GetRight())
		assert.equals(520, frame:GetBottom())
		assert.equals(560, frame:GetTop())
		assert.same({ 970, 540 }, { frame:GetCenter() })

		local child = CreateFrame("Frame", nil, frame)
		child:SetScale(2)
		child:SetSize(10, 10)
		child:SetPoint("BOTTOMLEFT")
		assert.same({ 460, 260, 10, 10 }, { child:GetRect() })

		UIParent:SetSize(1000, 500)
		assert.same({ 510, 250 }, { frame:GetCenter() })
		assert.equals(1000, GetScreenWidth())
	end)

	it("anchors to a region by its global name", function()
		local frame = CreateFrame("Frame", "GapsNamedAnchor", UIParent)
		local other = CreateFrame("Frame", nil, UIParent)
		other:SetPoint("TOP", "GapsNamedAnchor", "BOTTOM")
		assert.equals(frame, select(2, other:GetPoint(1)))
		other:SetAllPoints("GapsNamedAnchor")
		assert.equals(frame, select(2, other:GetPoint(1)))
		assert.has_error(function() other:SetPoint("TOP", "GapsMissingRegion") end)
		_G.GapsNamedAnchor = nil
	end)

	it("answers HasScript for handlers", function()
		local frame = CreateFrame("Button", nil, UIParent)
		assert.is_true(frame:HasScript("OnClick"))
		assert.is_true(frame:HasScript("OnEnter"))
		assert.is_false(frame:HasScript("Click"))
	end)

	it("provides a bit library where the Lua has none", function()
		local native = _G.bit
		_G.bit = nil
		Mock.Install()
		local installed = _G.bit
		_G.bit = native
		assert.equals(Mock.BIT, installed)
		assert.equals(8, installed.band(12, 10))
		assert.equals(14, installed.bor(12, 10))
		assert.equals(6, installed.bxor(12, 10))
		assert.equals(16, installed.lshift(1, 4))
		assert.equals(1, installed.rshift(16, 4))
		assert.equals(2 ^ 32 - 1, installed.bnot(0))
		Mock.Install()
		assert.equals(native, _G.bit)
	end)

	it("defines the client globals addons read", function()
		assert.equals("|cff19ff19", GREEN_FONT_COLOR_CODE)
		assert.equals("|cffff2020", RED_FONT_COLOR_CODE)
		assert.equals("|cff808080", GRAY_FONT_COLOR_CODE)
		assert.equals("|cffffff99", LIGHTYELLOW_FONT_COLOR_CODE)
		assert.same({ 0.5, 0.5, 0.5 }, { (function(r, g, b) return math.floor(r * 10 + 0.5) / 10,
			math.floor(g * 10 + 0.5) / 10, math.floor(b * 10 + 0.5) / 10 end)(GRAY_FONT_COLOR:GetRGB()) })
		local colors = C_UIColor.GetColors()
		assert.equals("NORMAL_FONT_COLOR", colors[1].baseTag)

		assert.is_false(issecurevariable(_G, "UIParent"))
		assert.equals("Low", LOW)
		assert.equals("number", type(time()))
		assert.equals("string", type(date("%H:%M")))

		assert.is_false(IsLoggedIn())
		Mock.FireEvent("PLAYER_LOGIN")
		assert.is_true(IsLoggedIn())

		local guid = UnitGUID("player")
		assert.equals("Player-1-00000001", guid)
		assert.same({ "Warrior", "WARRIOR", "Human", "Human", 2, "Tester", "TestRealm" }, { GetPlayerInfoByGUID(guid) })
		assert.is_nil(GetPlayerInfoByGUID("Player-1-99999999"))
		assert.same({ "WARRIOR", 1 }, { UnitClassBase("player") })
		assert.same({ className = "Mage", classFile = "MAGE", classID = 8 }, C_CreatureInfo.GetClassInfo(8))
		assert.equals(60, UnitLevel("player"))
		assert.equals(0, GetMoney())
		assert.equals("Stormwind City", GetZoneText())

		assert.equals(ChatFrame1, DEFAULT_CHAT_FRAME)
		-- Blizzard_StaticPopup's, with its shared dialogs.
		assert.equals("function", type(StaticPopupDialogs.GENERIC_CONFIRMATION.OnAccept))
		assert.is_false(Menu.GetManager():IsAnyMenuOpen())
		assert.has_no_error(function() UIDropDownMenu_Initialize(DropDownList1, function() end) end)
		assert.is_false(DropDownList1:IsShown())
	end)
end)

describe("wowmock gaps from Socialite's proof", function()
	before_each(function()
		Mock.ClearExtensions()
		Mock.Install()
	end)

	it("re-levels a reparented frame to its new parent's level + 1", function()
		local high = CreateFrame("Frame", nil, UIParent)
		high:SetFrameLevel(10)
		local frame = CreateFrame("Frame", nil, UIParent)
		local child = CreateFrame("Frame", nil, frame)
		frame:SetParent(high)
		assert.equals(11, frame:GetFrameLevel())
		assert.equals(12, child:GetFrameLevel())
		local fixed = CreateFrame("Frame", nil, UIParent)
		fixed:SetFrameLevel(3)
		fixed:SetFixedFrameLevel(true)
		fixed:SetParent(high)
		assert.equals(3, fixed:GetFrameLevel())
	end)

	it("keeps a frame that uses its parent's level on that level, also after the parent's level changes", function()
		local parent = CreateFrame("Frame", nil, UIParent)
		parent:SetFrameLevel(5)
		local frame = CreateFrame("Frame", nil, parent)
		local child = CreateFrame("Frame", nil, frame)
		assert.is_false(frame:IsUsingParentLevel())
		frame:SetUsingParentLevel(true)
		assert.is_true(frame:IsUsingParentLevel())
		assert.same({ 5, 6 }, { frame:GetFrameLevel(), child:GetFrameLevel() })
		parent:SetFrameLevel(9)
		assert.same({ 9, 10 }, { frame:GetFrameLevel(), child:GetFrameLevel() })
		frame:SetUsingParentLevel(false)
		assert.equals(10, frame:GetFrameLevel())
		-- XML useParentLevel="true", as SharedTooltipTemplates.xml gives the tooltip's NineSlice.
		local tooltip = CreateFrame("GameTooltip", nil, UIParent, "GameTooltipTemplate")
		tooltip:SetFrameLevel(12)
		assert.is_true(tooltip.NineSlice:IsUsingParentLevel())
		assert.equals(12, tooltip.NineSlice:GetFrameLevel())
	end)

	it("lays a scroll child out at the scroll frame's top left, moved by the scroll", function()
		local scroll = CreateFrame("ScrollFrame", nil, UIParent)
		assert.is_true(scroll:IsObjectType("Frame"))
		scroll:SetSize(100, 50)
		scroll:SetPoint("TOPLEFT")
		local child = CreateFrame("Frame")
		child:SetSize(100, 200)
		scroll:SetScrollChild(child)
		assert.equals(child, scroll:GetScrollChild())
		assert.equals(scroll, child:GetParent())
		assert.same({ "TOPLEFT", scroll, "TOPLEFT", 0, 0 }, { child:GetPoint(1) })
		assert.equals(1080, child:GetTop())
		scroll:SetVerticalScroll(30)
		assert.equals(30, scroll:GetVerticalScroll())
		assert.equals(1110, child:GetTop())
	end)

	it("builds Blizzard's TooltipBackdropTemplate NineSlice and colours it through its mixin", function()
		local frame = CreateFrame("Frame", nil, UIParent, "TooltipBackdropTemplate")
		local nineSlice = frame.NineSlice
		assert.equals(frame, nineSlice:GetParent())
		assert.equals("Tooltip-NineSlice-Center", nineSlice.Center.__state.atlas)
		assert.same({ 7, 7 }, { nineSlice.TopLeftCorner:GetSize() })
		assert.same({ "TOPLEFT", nineSlice.TopLeftCorner, "TOPRIGHT", 0, 0 }, { nineSlice.TopEdge:GetPoint(1) })
		local r, g, b = TOOLTIP_DEFAULT_BACKGROUND_COLOR:GetRGB()
		assert.same({ r, g, b, 1 }, { frame:GetBackdropColor() })
		assert.same({ r, g, b, 1 }, nineSlice.Center.__state.vertexColor)
		frame:SetBackdropBorderColor(1, 0, 0, 1)
		assert.same({ 1, 0, 0, 1 }, nineSlice.RightEdge.__state.vertexColor)
		assert.same({ 1, 0, 0, 1 }, { frame:GetBackdropBorderColor() })
	end)
end)

describe("wowmock gaps Socialite still stubbed after v0.1.1", function()
	before_each(function()
		Mock.ClearExtensions()
		Mock.Install()
	end)

	it("reads nil for methods a modelled widget lacks, like the client", function()
		local scroll = CreateFrame("ScrollFrame", nil, UIParent)
		assert.is_nil(scroll.StripTextures)
		assert.is_nil(scroll.CreateBackdrop)
		assert.is_nil(scroll.SetBackdrop)
		assert.equals("function", type(scroll.SetScrollChild))
		assert.equals("function", type(scroll.GetAnchor))
		local templated = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
		assert.equals("function", type(templated.SetBackdrop))
		assert.equals("function", type(Mock.NewObject("Unmodelled").StripTextures))
	end)

	it("defines Blizzard's TooltipBackdropTemplateMixin and builds the template from it", function()
		assert.equals("table", type(TooltipBackdropTemplateMixin))
		for _, key in ipairs({ "TooltipBackdropOnLoad", "SetBackdropColor", "GetBackdropColor", "SetBackdropBorderColor",
			"GetBackdropBorderColor" }) do
			assert.equals("function", type(TooltipBackdropTemplateMixin[key]), key)
		end
		local frame = CreateFrame("Frame", nil, UIParent, TooltipBackdropTemplateMixin and "TooltipBackdropTemplate")
		assert.equals(TooltipBackdropTemplateMixin.SetBackdropColor, frame.SetBackdropColor)
		frame:SetBackdropColor(0, 0, 0, 0.5)
		assert.same({ 0, 0, 0, 0.5 }, { frame:GetBackdropColor() })
	end)

	it("places GameTooltip at its owner and shows its lines", function()
		local owner = CreateFrame("Frame", nil, UIParent)
		GameTooltip:SetOwner(owner, "ANCHOR_RIGHT", 4, 0)
		assert.same({ "BOTTOMLEFT", owner, "TOPRIGHT", 4, 0 }, { GameTooltip:GetPoint(1) })
		GameTooltip:SetText("Title", 1, 1, 1)
		GameTooltip:AddDoubleLine("Left", "Right")
		GameTooltip:Show()
		assert.is_true(GameTooltip:IsOwned(owner))
		assert.equals(2, GameTooltip:NumLines())
		assert.equals("Title", GameTooltipTextLeft1:GetText())
		assert.same({ "Left", "Right" }, { GameTooltipTextLeft2:GetText(), GameTooltipTextRight2:GetText() })
		assert.is_false(GameTooltipTextRight1:IsShown())
		GameTooltip:AddLine("Third")
		assert.equals("Third", _G.GameTooltipTextLeft3:GetText())

		-- A new owner starts empty; hiding drops the owner.
		GameTooltip:SetOwner(UIParent, "ANCHOR_NONE")
		assert.equals(0, GameTooltip:NumLines())
		assert.is_false(GameTooltipTextLeft1:IsShown())
		GameTooltip:Hide()
		assert.is_nil(GameTooltip:GetOwner())
	end)

	it("installs GameTooltip, its fonts and the class tables without InstallUI", function()
		assert.equals(GameTooltip, _G.GameTooltip)
		assert.is_true(GameTooltip:IsObjectType("GameTooltip"))
		assert.equals(UIParent, GameTooltip:GetParent())
		assert.equals("GameTooltip", GameTooltip:GetName())
		assert.equals(12, select(2, GameTooltipText:GetFont()))
		assert.equals(14, select(2, GameTooltipHeaderText:GetFont()))
		assert.equals("ffc69b6d", RAID_CLASS_COLORS.WARRIOR.colorStr)
		assert.equals("ffffffff", RAID_CLASS_COLORS.PRIEST.colorStr)
		assert.equals("|cff3fc7ebJaina|r", RAID_CLASS_COLORS.MAGE:WrapTextInColorCode("Jaina"))
		assert.equals("Priest", LOCALIZED_CLASS_NAMES_MALE.PRIEST)
		assert.equals("Priest", LOCALIZED_CLASS_NAMES_FEMALE.PRIEST)
		for classID = 1, 11 do
			local info = C_CreatureInfo.GetClassInfo(classID)
			if info then
				assert.is_not_nil(RAID_CLASS_COLORS[info.classFile], info.classFile)
				assert.equals(info.className, LOCALIZED_CLASS_NAMES_MALE[info.classFile])
			end
		end
	end)

	it("defines ChatEdit_InsertLink for AceGUI's hooksecurefunc", function()
		local hooked
		hooksecurefunc("ChatEdit_InsertLink", function(text) hooked = text end)
		assert.is_false(ChatEdit_InsertLink("|Hitem:19019|h[Thunderfury]|h"))
		assert.equals("|Hitem:19019|h[Thunderfury]|h", hooked)
		assert.has_error(function() hooksecurefunc("GapsNoSuchFunction", function() end) end)
	end)

	it("answers the XP and pet battle calls Titan's setup makes", function()
		assert.same({ 1200, 5000 }, { UnitXP("player"), UnitXPMax("player") })
		Mock.xp, Mock.xpMax = 0, 1000
		assert.same({ 0, 1000 }, { UnitXP("player"), UnitXPMax("player") })
		assert.has_error(function() UnitXP() end)
		assert.is_false(IsResting())
		assert.is_false(C_PetBattles.IsInBattle())
		Mock.inPetBattle = true
		assert.is_true(C_PetBattles.IsInBattle())
	end)
end)

describe("wowmock gaps from FramesUI", function()
	before_each(function()
		Mock.ClearExtensions()
		Mock.Install()
		Mock.InstallUI()
	end)

	it("answers the physical screen size PixelUtil reads", function()
		assert.same({ 1920, 1080 }, { GetPhysicalScreenSize() })
		assert.near(768 / 1080, PixelUtil.GetPixelToUIUnitFactor(), 1e-9)
		Mock.SCREEN = { width = 2560, height = 1440 }
		assert.same({ 2560, 1440 }, { GetPhysicalScreenSize() })
		Mock.SCREEN = { width = 1920, height = 1080 }
	end)

	it("shows an addon's files in debugstack under Interface/AddOns/<addon>", function()
		Helpers.Loader.LoadToc("spec/fixtures/stack/StackAddon/StackAddon.toc", "StackAddon")
		assert.equals("StackAddon", StackAddonFolder)
		assert.equals("Interface/AddOns/StackAddon/Core/Init.lua:3: in function 'Here'\n...\n", StackAddonFirst)
		assert.equals("Interface/AddOns/StackAddon/Core/Init.lua:5: in main chunk\n...\n", StackAddonCaller)
	end)

	it("keeps the first count1 and last count2 lines of debugstack", function()
		local function Deep(n)
			if n == 0 then return debugstack(1, 2, 1) end
			return (Deep(n - 1))
		end
		local lines = {}
		for line in Deep(5):gmatch("[^\n]+") do lines[#lines + 1] = line end
		assert.equals(4, #lines)
		assert.is_not_nil(lines[1]:find("client_gaps_spec.lua:%d+: in function 'Deep'"), lines[1])
		assert.equals("...", lines[3])
		assert.equals("", debugstack(1000))
		local thread = coroutine.create(function() coroutine.yield() end)
		coroutine.resume(thread)
		-- With a thread, its stack: yield, then the coroutine's function.
		local stack = debugstack(thread)
		assert.equals("[C]:", stack:sub(1, 4))
		assert.is_not_nil(stack:find("\n[^\n]*client_gaps_spec%.lua:%d+: in function <"), stack)
	end)

	it("runs OnAttributeChanged on every SetAttribute, and not for SetAttributeNoHandler", function()
		local frame = CreateFrame("Frame")
		local changes = {}
		frame:SetScript("OnAttributeChanged", function(_, name, value) changes[#changes + 1] = name .. "=" .. tostring(value) end)
		frame:SetAttribute("panel-update", true)
		frame:SetAttribute("panel-update", true)
		frame:SetAttributeNoHandler("quiet", 1)
		assert.same({ "panel-update=true", "panel-update=true" }, changes)
		assert.equals(1, frame:GetAttribute("quiet"))
	end)

	it("keeps the joined value of concatenated secrets", function()
		local joined = Mock.Secret("Tester") .. " " .. Mock.Secret("Smith")
		assert.is_true(Mock.IsSecret(joined))
		assert.equals("Tester Smith", joined.secretValue)
	end)

	it("answers an empty edit box's text with an empty string", function()
		local box = CreateFrame("EditBox", nil, UIParent)
		assert.equals("", box:GetText())
		box:SetText("12")
		assert.equals("12", box:GetText())
	end)
end)
