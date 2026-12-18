--[[
An addon's XML on the mock, the way the client loads it. Xml.Parse turns a
file into an element tree; Xml.Load walks a <Ui> in document order:

  <Script file>, <Include file>  handed to the loader (`load`)
  <Script> with a body           run as Lua
  virtual frames                 templates CreateFrame can inherit (Mock.templates)
  intrinsic frames               frame types CreateFrame and XML tags can name
                                 (Mock.intrinsics), on their base type's object
  virtual <Texture>, <FontString>, <Line>, <MaskTexture>
                                 templates regions inherit (Mock.regionTemplates)
  other frames                   created with their size, anchors, layers, special
                                 textures, child frames (a <ScrollChild> too), key
                                 values and scripts;
                                 children's OnLoad runs before their parent's
  <Font>                         a font object (a virtual one too, unless one has its name)
  virtual <AnimationGroup>       templates animation groups inherit (Mock.animationTemplates)

Frames and regions get their mixin=, secureMixin= and <Mixins> tables first. Their
<Animations> become animation groups (wowmock/animation.lua). A <MaskTexture>
masks the textures its <MaskedTextures> name once their frame is built. Elements
the mock has no model for (backdrops, insets, ...) are skipped.
]]
local Mock = require("wowmock")
local Methods = Mock.Methods

local Xml = {}

-- Parsing ---------------------------------------------------------------------

local ENTITIES = { lt = "<", gt = ">", amp = "&", quot = '"', apos = "'" }

local function Unescape(text)
	return (text:gsub("&(%a+);", function(name) return ENTITIES[name] end))
end

local function Attributes(text)
	local attributes = {}
	for key, _, value in text:gmatch("([%w_:]+)%s*=%s*([\"'])(.-)%2") do attributes[key] = Unescape(value) end
	return attributes
end

local function EscapeCData(body)
	return (body:gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
end

-- { tag, attributes, children, text } per element; the document is the root.
function Xml.Parse(text, path)
	text = text:gsub("<!%[CDATA%[(.-)%]%]>", EscapeCData):gsub("<!%-%-.-%-%->", ""):gsub("<%?.-%?>", "")
	local root = { tag = "#document", attributes = {}, children = {} }
	local stack, position = { root }, 1
	while true do
		local first, last, closing, tag, attributes, selfClosing = text:find("<(/?)([%w_:]+)(.-)(/?)>", position)
		if not first then break end
		local top = stack[#stack]
		local between = text:sub(position, first - 1)
		if between:find("%S") then top.text = (top.text or "") .. Unescape(between) end
		if closing == "/" then
			if top.tag ~= tag then
				error(string.format("%s: </%s> closes <%s>", path or "xml", tag, top.tag), 0)
			end
			stack[#stack] = nil
		else
			local element = { tag = tag, attributes = Attributes(attributes), children = {} }
			top.children[#top.children + 1] = element
			if selfClosing ~= "/" then stack[#stack + 1] = element end
		end
		position = last + 1
	end
	if #stack > 1 then error(string.format("%s: <%s> is never closed", path or "xml", stack[#stack].tag), 0) end
	return root
end

local function Child(element, tag)
	for _, child in ipairs(element.children) do
		if child.tag == tag then return child end
	end
end

-- The children of every `tag` element in `element`: a frame may have
-- several <Layers>, <Frames> or <KeyValues> blocks.
local function Children(element, tag)
	local children = {}
	for _, child in ipairs(element.children) do
		if child.tag == tag then
			for _, grandchild in ipairs(child.children) do children[#children + 1] = grandchild end
		end
	end
	return children
end

local function True(value) return value == "true" end

-- Frames ------------------------------------------------------------------------

Xml.FRAME_TYPES = {}
for tag in ([[Frame Button CheckButton Slider StatusBar EditBox ScrollFrame GameTooltip Cooldown Model PlayerModel
	ModelScene ColorSelect MessageFrame ScrollingMessageFrame SimpleHTML MovieFrame EventFrame DropdownButton
	ItemButton Minimap QuestPOIFrame ScenarioPOIFrame]]):gmatch("%S+") do
	Xml.FRAME_TYPES[tag] = true
end

-- A frame element's tag: a frame type, or an intrinsic XML declared.
function Xml.IsFrameTag(tag)
	return Xml.FRAME_TYPES[tag] or Mock.intrinsics[tag] ~= nil
end

local REGION_TAGS = { Texture = true, FontString = true, Line = true, MaskTexture = true }

-- Special regions a frame element declares, and the setter that takes them.
local SLOTS = {
	NormalTexture = "SetNormalTexture", PushedTexture = "SetPushedTexture",
	HighlightTexture = "SetHighlightTexture", DisabledTexture = "SetDisabledTexture",
	CheckedTexture = "SetCheckedTexture", DisabledCheckedTexture = "SetDisabledCheckedTexture",
	ThumbTexture = "SetThumbTexture", BarTexture = "SetStatusBarTexture", ButtonText = "SetFontString",
}
local SLOT_LAYERS = { HighlightTexture = "HIGHLIGHT", ButtonText = "OVERLAY" }
-- A button's font styles by state; a ButtonText without inherits takes the normal one.
local FONT_SLOTS = {
	NormalFont = "SetNormalFontObject", DisabledFont = "SetDisabledFontObject",
	HighlightFont = "SetHighlightFontObject",
}
-- Where a button's slot region without anchors goes, as in the client: its
-- state textures cover the button, its text sits at the centre.
local SLOT_DEFAULT_POINTS = {
	NormalTexture = "fill", PushedTexture = "fill", HighlightTexture = "fill", DisabledTexture = "fill",
	CheckedTexture = "fill", DisabledCheckedTexture = "fill", ButtonText = "CENTER",
}

-- Script handler parameters after self.
local HANDLER_ARGS = {
	OnEvent = "event, ...", OnClick = "button, down", OnUpdate = "elapsed", OnEnter = "motion", OnLeave = "motion",
	OnMouseDown = "button", OnMouseUp = "button", OnMouseWheel = "delta", OnDragStart = "button",
	OnDragStop = "button", OnValueChanged = "value, userInput", OnSizeChanged = "width, height",
	OnKeyDown = "key", OnKeyUp = "key", OnTextChanged = "userInput", OnAttributeChanged = "name, value",
}

-- "$parentText" with the nearest named ancestor; nil without one.
local function ResolveName(name, parent)
	if not name or not name:find("%$[pP]arent") then return name end
	local ancestor = parent
	while ancestor and not ancestor.__state.name do ancestor = ancestor.__state.parent end
	if not ancestor then return nil end
	return (name:gsub("%$[pP]arent", ancestor.__state.name))
end

-- The region a key path names from `start`: "Icon", "$parent.Bar.Fill".
local function FollowKey(start, key, attribute)
	local target = start
	for part in key:gmatch("[^.]+") do
		if part:match("^%$[pP]arent$") then target = target.__state.parent else target = target[part] end
		if not target then error(attribute .. " " .. key .. " names no region", 0) end
	end
	return target
end

-- relativeTo="$parentIcon" / "UIParent", relativeKey="$parent.Icon" / "$parent.$parent".
local function RelativeRegion(anchor, region)
	local parent = region.__state.parent
	local key = anchor.attributes.relativeKey
	if key then return FollowKey(region, key, "relativeKey") end
	local name = anchor.attributes.relativeTo
	if not name then return nil end
	if name:match("^%$[pP]arent$") then return parent end
	return rawget(_G, ResolveName(name, parent))
end

local function Dimension(element)
	local source = Child(element, "AbsDimension") or element
	return tonumber(source.attributes.x), tonumber(source.attributes.y)
end

local function CopyMixin(region, element, name, secureDelegates)
	local mixin = rawget(_G, name)
	if type(mixin) ~= "table" then error(element.tag .. " names no mixin " .. name, 0) end
	for field, value in pairs(mixin) do
		if secureDelegates and type(value) == "function" then value = Mock.SecureDelegate(value) end
		rawset(region, field, value)
	end
end

-- mixin="AMixin, BMixin", secureMixin and <Mixins><Mixin key="AMixin"/>
-- copy each named global table's fields into the region before its content
-- and scripts, like Mixin(). The mock has one table per object, so a
-- <Mixin secureDelegates="true"> (the methods addons may call) goes last and
-- its methods run untainted, like the client's secure delegates.
local function ApplyMixins(region, element)
	for _, key in ipairs({ "mixin", "secureMixin" }) do
		for name in (element.attributes[key] or ""):gmatch("[^,%s]+") do CopyMixin(region, element, name) end
	end
	local mixins = Child(element, "Mixins")
	for _, secureDelegates in ipairs({ false, true }) do
		for _, mixin in ipairs(mixins and mixins.children or {}) do
			if True(mixin.attributes.secureDelegates) == secureDelegates then
				CopyMixin(region, element, mixin.attributes.key, secureDelegates)
			end
		end
	end
end

-- The client skips an anchor whose relativeKey names nothing (and logs it).
-- Blizzard's own XML has a few; any other file's raises the error.
local function SetAnchor(region, anchor, path)
	local x, y = Dimension(Child(anchor, "Offset") or anchor)
	local point = anchor.attributes.point
	local ok, relative = pcall(RelativeRegion, anchor, region)
	if not ok then
		if path and path:find("/Interface/AddOns/Blizzard_", 1, true) then return end
		error(relative, 0)
	end
	region:SetPoint(point, relative, anchor.attributes.relativePoint or point, x or 0, y or 0)
end

-- Work that waits until the frame element being built has all its regions
-- and child frames: anchors that name one not built yet, and masks.
local pending

-- Runs `work` once the frame element being built is done, or now outside one.
local function Defer(work)
	if pending then pending[#pending + 1] = work else work() end
end

local function ApplyLayout(region, element, path)
	ApplyMixins(region, element)
	local attributes = element.attributes
	if attributes.hidden then region.__state.shown = not True(attributes.hidden) end
	if attributes.alpha then region:SetAlpha(tonumber(attributes.alpha)) end
	local parent = region.__state.parent
	if attributes.parentKey and parent then rawset(parent, attributes.parentKey, region) end
	if attributes.parentArray and parent then
		local list = rawget(parent, attributes.parentArray) or {}
		list[#list + 1] = region
		rawset(parent, attributes.parentArray, list)
	end
	local size = Child(element, "Size")
	if size then
		local width, height = Dimension(size)
		if width then region:SetWidth(width) end
		if height then region:SetHeight(height) end
	end
	if True(attributes.setAllPoints) then region:SetAllPoints() end
	local anchors = Child(element, "Anchors")
	for _, anchor in ipairs(anchors and anchors.children or {}) do
		local ok, err = pcall(SetAnchor, region, anchor, path)
		if not ok then
			-- A layer may anchor to a child frame the element builds later.
			if not pending then error(err, 0) end
			Defer(function() SetAnchor(region, anchor, path) end)
		end
	end
end

local function Color(element)
	local color = Child(element, "Color")
	if not color then return nil end
	local a = color.attributes
	return tonumber(a.r) or 0, tonumber(a.g) or 0, tonumber(a.b) or 0, tonumber(a.a) or 1
end

-- <MaskedTextures><MaskedTexture childKey="Icon"/>: the textures the mask
-- masks, by key paths from the mask's frame ("$parent.Glow.Fog" too).
local function AddMaskedTextures(mask, element)
	local masked = Child(element, "MaskedTextures")
	for _, child in ipairs(masked and masked.children or {}) do
		FollowKey(mask.__state.parent, child.attributes.childKey, "MaskedTexture childKey"):AddMaskTexture(mask)
	end
end

local CreateAnimations

-- A Texture, FontString, Line or MaskTexture element's content built into
-- `region`, its inherited templates' first (a FontString's font object among them).
local function BuildRegion(region, element, path)
	local attributes = element.attributes
	Mock.ApplyRegionTemplates(region, attributes.inherits)
	if region.__type == "FontString" then
		-- font= names a font object, or a font file with its height.
		local font = attributes.font
		if font and type(rawget(_G, font)) == "table" then
			region.__state.fontObject = font
		elseif font then
			region:SetFont(font, tonumber(attributes.fontHeight) or 12, attributes.outline or "")
		end
		if attributes.text then
			local text = rawget(_G, attributes.text)
			region:SetText(type(text) == "string" and text or attributes.text)
		end
		if attributes.justifyH then region:SetJustifyH(attributes.justifyH) end
		if attributes.justifyV then region:SetJustifyV(attributes.justifyV) end
		if Child(element, "Color") then region:SetTextColor(Color(element)) end
	elseif region.__type ~= "Line" then
		local state = region.__state
		if attributes.file then region:SetTexture(attributes.file, state.wrapH, state.wrapV) end
		if attributes.atlas then region:SetAtlas(attributes.atlas, True(attributes.useAtlasSize)) end
		-- Wrap modes hold for an atlas too, which takes none through its setter.
		if attributes.hWrapMode then state.wrapH = attributes.hWrapMode end
		if attributes.vWrapMode then state.wrapV = attributes.vWrapMode end
		if attributes.horizTile then region:SetHorizTile(True(attributes.horizTile)) end
		if attributes.vertTile then region:SetVertTile(True(attributes.vertTile)) end
		if attributes.alphaMode then region:SetBlendMode(attributes.alphaMode) end
		if True(attributes.desaturated) then region:SetDesaturated(true) end
		if Child(element, "Color") then region:SetColorTexture(Color(element)) end
		local coords = Child(element, "TexCoords")
		if coords then
			local a = coords.attributes
			region:SetTexCoord(tonumber(a.left) or 0, tonumber(a.right) or 1, tonumber(a.top) or 0, tonumber(a.bottom) or 1)
		end
	end
	ApplyLayout(region, element, path)
	if Child(element, "MaskedTextures") then Defer(function() AddMaskedTextures(region, element) end) end
	CreateAnimations(region, element, path)
end

-- A Texture, FontString, Line or MaskTexture element on `frame`. A FontString without
-- inherits takes `font` (a button's NormalFont style for its ButtonText).
local function CreateRegion(frame, element, kind, layer, sublevel, font, path)
	local name = ResolveName(element.attributes.name, frame)
	local region
	if kind == "FontString" then
		region = frame:CreateFontString(name, layer, not element.attributes.inherits and font or nil)
	elseif kind == "Line" then
		region = frame:CreateLine(name, layer, nil, sublevel)
	elseif kind == "MaskTexture" then
		region = frame:CreateMaskTexture(name, layer, nil, sublevel)
	else
		region = frame:CreateTexture(name, layer, nil, sublevel)
	end
	BuildRegion(region, element, path)
	return region
end

local function KeyValue(element)
	local a = element.attributes
	if a.type == "number" then return tonumber(a.value) end
	if a.type == "boolean" then return True(a.value) end
	if a.type == "global" then return rawget(_G, a.value) end
	return a.value
end

local function CompileScript(element, path)
	local a = element.attributes
	if a["function"] then
		local fn = rawget(_G, a["function"])
		if type(fn) ~= "function" then error(path .. ": " .. element.tag .. " names no function " .. a["function"], 0) end
		return fn
	end
	if a.method then
		local method = a.method
		return function(self, ...) return self[method](self, ...) end
	end
	local body = element.text or ""
	if not body:find("%S") then return nil end
	local args = HANDLER_ARGS[element.tag] or "..."
	local source = "return function(self, " .. args .. ")\n" .. body .. "\nend"
	return assert(loadstring(source, "@" .. path .. " " .. element.tag))()
end

-- An intrinsic's own handlers without an intrinsicOrder run before the
-- frame's (precall): Blizzard's templates leave OnLoad_Intrinsic to them.
local function ApplyScripts(frame, element, path, intrinsic)
	local scripts = Child(element, "Scripts")
	-- Blizzard's own XML handlers are secure code (Mock.MarkSecure).
	local secure = path:find(require("wowmock.blizzard").dir, 1, true) ~= nil
	for _, script in ipairs(scripts and scripts.children or {}) do
		local fn = CompileScript(script, path)
		if secure then Mock.MarkSecure(fn) end
		local previous = frame.__state.scripts[script.tag]
		local inherit = script.attributes.inherit
		local order = script.attributes.intrinsicOrder or intrinsic and "precall" or nil
		if fn and order then
			-- An intrinsic's precall or postcall handler (Methods:RunScript).
			frame.__state.intrinsicScripts = frame.__state.intrinsicScripts or {}
			frame.__state.intrinsicScripts[script.tag] = frame.__state.intrinsicScripts[script.tag] or {}
			frame.__state.intrinsicScripts[script.tag][order] = fn
		elseif fn and previous and inherit == "prepend" then
			frame.__state.scripts[script.tag] = function(...) fn(...); return previous(...) end
			if secure and Mock.IsSecureHandler(previous) then Mock.MarkSecure(frame.__state.scripts[script.tag]) end
		elseif fn and previous and inherit == "append" then
			frame.__state.scripts[script.tag] = function(...) previous(...); return fn(...) end
			if secure and Mock.IsSecureHandler(previous) then Mock.MarkSecure(frame.__state.scripts[script.tag]) end
		elseif fn then
			frame.__state.scripts[script.tag] = fn
		end
	end
end

-- Animations ------------------------------------------------------------------

-- Animation attributes and the setter each feeds; pairs set two values at once.
local ANIMATION_SETTERS = {
	{ "duration", "SetDuration" }, { "startDelay", "SetStartDelay" }, { "endDelay", "SetEndDelay" },
	{ "order", "SetOrder" }, { "fromAlpha", "SetFromAlpha" }, { "toAlpha", "SetToAlpha" },
	{ "degrees", "SetDegrees" }, { "radians", "SetRadians" },
	{ "flipBookRows", "SetFlipBookRows" }, { "flipBookColumns", "SetFlipBookColumns" },
	{ "flipBookFrames", "SetFlipBookFrames" }, { "flipBookFrameWidth", "SetFlipBookFrameWidth" },
	{ "flipBookFrameHeight", "SetFlipBookFrameHeight" },
}
local ANIMATION_PAIRS = {
	{ "offsetX", "offsetY", "SetOffset" }, { "offsetU", "offsetV", "SetOffset" }, { "scaleX", "scaleY", "SetScale" },
	{ "fromScaleX", "fromScaleY", "SetScaleFrom" }, { "toScaleX", "toScaleY", "SetScaleTo" },
}

local function BuildAnimation(group, element, path)
	local a = element.attributes
	local anim = group:CreateAnimation(element.tag, a.name)
	ApplyMixins(anim, element)
	if a.parentKey then rawset(group, a.parentKey, anim) end
	for _, setter in ipairs(ANIMATION_SETTERS) do
		local value = tonumber(a[setter[1]])
		if value then anim[setter[2]](anim, value) end
	end
	for _, pair in ipairs(ANIMATION_PAIRS) do
		if a[pair[1]] or a[pair[2]] then anim[pair[3]](anim, tonumber(a[pair[1]]) or 0, tonumber(a[pair[2]]) or 0) end
	end
	if a.smoothing then anim:SetSmoothing(a.smoothing) end
	if a.childKey then anim:SetChildKey(a.childKey) end
	if a.targetKey then anim:SetTargetKey(a.targetKey) end
	if a.target then anim:SetTargetName(ResolveName(a.target, group.__state.parent)) end
	local origin = Child(element, "Origin")
	if origin then
		local x, y = Dimension(Child(origin, "Offset") or origin)
		anim:SetOrigin(origin.attributes.point or "CENTER", x or 0, y or 0)
	end
	ApplyScripts(anim, element, path)
end

-- An <AnimationGroup> element's content built into `group`, its inherited
-- templates' first.
local function BuildAnimationGroup(group, element, path)
	Mock.ApplyAnimationTemplates(group, element.attributes.inherits)
	ApplyMixins(group, element)
	local a = element.attributes
	if a.looping then group:SetLooping(a.looping) end
	if True(a.setToFinalAlpha) then group:SetToFinalAlpha(true) end
	for _, child in ipairs(element.children) do
		if child.tag ~= "Scripts" then BuildAnimation(group, child, path) end
	end
	ApplyScripts(group, element, path)
end

-- The <Animations> of a frame or region element.
function CreateAnimations(owner, element, path)
	local animations = Child(element, "Animations")
	for _, child in ipairs(animations and animations.children or {}) do
		if child.tag == "AnimationGroup" then
			local group = owner:CreateAnimationGroup(ResolveName(child.attributes.name, owner))
			if child.attributes.parentKey then rawset(owner, child.attributes.parentKey, group) end
			BuildAnimationGroup(group, child, path)
		end
	end
end

local CreateFrameElement

-- A frame element's content built into `frame` (a template's, its own, or
-- an intrinsic's).
local function BuildFrame(frame, element, path, intrinsic)
	local attributes = element.attributes
	if attributes.id then Methods.SetID(frame, tonumber(attributes.id)) end
	if attributes.frameStrata then frame:SetFrameStrata(attributes.frameStrata) end
	if True(attributes.useParentLevel) then Methods.SetUsingParentLevel(frame, true) end
	if attributes.frameLevel then frame:SetFrameLevel(tonumber(attributes.frameLevel)) end
	if attributes.enableMouse then Methods.EnableMouse(frame, True(attributes.enableMouse)) end
	if attributes.enableMouseClicks then Methods.SetMouseClickEnabled(frame, True(attributes.enableMouseClicks)) end
	if attributes.enableMouseMotion then Methods.SetMouseMotionEnabled(frame, True(attributes.enableMouseMotion)) end
	if attributes.movable then Methods.SetMovable(frame, True(attributes.movable)) end
	local insets = Child(element, "HitRectInsets")
	if insets then
		local inset = Child(insets, "AbsInset") or insets
		local value = function(side) return tonumber(inset.attributes[side]) or 0 end
		Methods.SetHitRectInsets(frame, value("left"), value("right"), value("top"), value("bottom"))
	end
	ApplyLayout(frame, element, path)
	local outer = pending
	pending = {}
	for _, layer in ipairs(Children(element, "Layers")) do
		for _, region in ipairs(layer.children) do
			if REGION_TAGS[region.tag] then
				CreateRegion(frame, region, region.tag, layer.attributes.level or "ARTWORK",
					tonumber(layer.attributes.textureSubLevel), nil, path)
			end
		end
	end
	for tag, setter in pairs(FONT_SLOTS) do
		local font = Child(element, tag)
		if font then Methods[setter](frame, font.attributes.style) end
	end
	for _, child in ipairs(element.children) do
		local setter = SLOTS[child.tag]
		if setter then
			local kind = child.tag == "ButtonText" and "FontString" or "Texture"
			local region = CreateRegion(frame, child, kind, SLOT_LAYERS[child.tag] or "ARTWORK", nil, frame.__state.normalFont, path)
			local default = SLOT_DEFAULT_POINTS[child.tag]
			if default == "fill" and region:GetNumPoints() == 0 then
				region:SetAllPoints()
			elseif default and region:GetNumPoints() == 0 then
				region:SetPoint(default)
			end
			frame[setter](frame, region)
		end
	end
	for _, keyValue in ipairs(Children(element, "KeyValues")) do
		rawset(frame, keyValue.attributes.key, KeyValue(keyValue))
	end
	for _, child in ipairs(Children(element, "Frames")) do
		if Xml.IsFrameTag(child.tag) then CreateFrameElement(child, frame, path) end
	end
	-- A scroll frame's <ScrollChild>: its one frame, set as the scroll child.
	for _, child in ipairs(Children(element, "ScrollChild")) do
		if Xml.IsFrameTag(child.tag) then frame:SetScrollChild(CreateFrameElement(child, frame, path)) end
	end
	local waiting = pending
	pending = outer
	for _, work in ipairs(waiting) do work() end
	CreateAnimations(frame, element, path)
	ApplyScripts(frame, element, path, intrinsic)
end

function CreateFrameElement(element, parent, path)
	local attributes = element.attributes
	if attributes.parent then parent = rawget(_G, attributes.parent) end
	local frame = Mock.NewFrame(element.tag, ResolveName(attributes.name, parent), parent, attributes.inherits)
	BuildFrame(frame, element, path)
	Methods.RunScript(frame, "OnLoad")
	return frame
end

local function RegisterTemplate(element, path)
	local inherits = element.attributes.inherits
	local function build(frame)
		Mock.ApplyTemplates(frame, inherits)
		BuildFrame(frame, element, path)
	end
	Mock.templates[element.attributes.name] = build
	Mock.xmlTemplates[element.attributes.name] = { build = build, inherits = inherits or "", element = element, path = path }
end

-- C_XMLUtil.GetTemplateInfo(name): a virtual frame template's frame type,
-- size and key values, its own over the ones it inherits; nil for anything
-- else (FrameFactory then takes the name as a native frame type).
function Xml.TemplateInfo(name)
	local xml = Mock.xmlTemplates[name]
	if not xml or not xml.element then return nil end
	local element = xml.element
	local intrinsic = Mock.intrinsics[element.tag]
	local info = { type = intrinsic and intrinsic.type or element.tag, width = 0, height = 0, keyValues = {},
		inherits = xml.inherits ~= "" and xml.inherits or nil, sourceLocation = xml.path }
	local sized = false
	for part in xml.inherits:gmatch("[^,%s]+") do
		local inherited = Xml.TemplateInfo(part)
		if inherited then
			if not sized and (inherited.width > 0 or inherited.height > 0) then
				info.width, info.height, sized = inherited.width, inherited.height, true
			end
			for _, keyValue in ipairs(inherited.keyValues) do info.keyValues[#info.keyValues + 1] = keyValue end
		end
	end
	local size = Child(element, "Size")
	if size then
		local width, height = Dimension(size)
		info.width, info.height = width or info.width, height or info.height
	end
	for _, keyValue in ipairs(Children(element, "KeyValues")) do
		local a = keyValue.attributes
		info.keyValues[#info.keyValues + 1] = { key = a.key, keyType = a.keyType or "string", type = a.type or "string", value = a.value }
	end
	return info
end

-- An intrinsic frame type: its frames are objects of the base type (an
-- intrinsic the mock models natively, like EventFrame, keeps its own type)
-- with the element's content built in.
local function RegisterIntrinsic(element, path)
	local a = element.attributes
	local base = Mock.intrinsics[element.tag]
	Mock.intrinsics[a.name] = {
		type = Xml.FRAME_TYPES[a.name] and a.name or base and base.type or element.tag,
		build = function(frame)
			if base then base.build(frame) end
			Mock.ApplyTemplates(frame, a.inherits)
			BuildFrame(frame, element, path, true)
		end,
	}
end

local function CreateFontElement(element, name)
	local a = element.attributes
	local font = rawget(_G, name or a.name) or CreateFont(name or a.name)
	-- It follows the font it inherits while it has none of its own, even one
	-- defined later.
	if a.inherits then font.__state.fontObject = a.inherits end
	local inherited = a.inherits and rawget(_G, a.inherits)
	if inherited and inherited:GetFont() then font:SetFont(inherited:GetFont()) end
	if a.font then font:SetFont(a.font, tonumber(a.height) or 12, a.outline or "") end
	if Child(element, "Color") then font:SetTextColor(Color(element)) end
end

-- Loading -----------------------------------------------------------------------

-- Runs a parsed <Ui> document. `load(path)` loads a <Script>/<Include> file.
-- A <ScopedModifier> (forbidden, hideFromGlobalEnv, ...) loads its elements
-- as if they stood in its place.
function Xml.Load(document, path, load)
	local dir = path:match("^(.*)/[^/]+$") or "."
	local function LoadElements(elements)
		for _, element in ipairs(elements) do
			local attributes = element.attributes
			if element.tag == "ScopedModifier" then
				LoadElements(element.children)
			elseif (element.tag == "Script" or element.tag == "Include") and attributes.file then
				load(dir .. "/" .. attributes.file:gsub("\\", "/"))
			elseif element.tag == "Script" and element.text then
				assert(loadstring(element.text, "@" .. path))()
			elseif element.tag == "FontFamily" and attributes.name then
				-- A font family is a font object with its roman member's font, as an enUS client uses.
				for _, member in ipairs(element.children) do
					local font = member.tag == "Member" and member.attributes.alphabet == "roman" and Child(member, "Font")
					if font then CreateFontElement(font, attributes.name) end
				end
			elseif element.tag == "Font" and attributes.name then
				-- A virtual font is a global font object too; it leaves one the mock made alone.
				if not True(attributes.virtual) or rawget(_G, attributes.name) == nil then CreateFontElement(element) end
			elseif element.tag == "AnimationGroup" and True(attributes.virtual) and attributes.name then
				Mock.animationTemplates[attributes.name] = function(group) BuildAnimationGroup(group, element, path) end
			elseif REGION_TAGS[element.tag] and True(attributes.virtual) and attributes.name then
				Mock.regionTemplates[attributes.name] = function(region) BuildRegion(region, element, path) end
			elseif Xml.IsFrameTag(element.tag) then
				if True(attributes.intrinsic) then
					RegisterIntrinsic(element, path)
				elseif True(attributes.virtual) then
					RegisterTemplate(element, path)
				else
					CreateFrameElement(element, nil, path)
				end
			end
		end
	end
	LoadElements((Child(document, "Ui") or document).children)
end

return Xml
