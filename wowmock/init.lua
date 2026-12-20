--[[
A mock of the WoW client API, enough to load an addon through its TOC and
test its logic offline (LuaJIT or Lua 5.1, the client's Lua semantics).

Widgets are plain tables that keep simple state and record calls. Methods
without an explicit implementation are accepted and recorded, so code can call
them, and tests can inspect obj.__calls (a list of { method, args... }). Every method call and documented
global function is held to the client API snapshot (wowmock/api.lua):
undocumented methods, rejected arguments and secrets where the client refuses
them raise errors. Protected calls in combat are dropped like the client drops
them (Mock.blockedCalls, ADDON_ACTION_BLOCKED).

Secret(v) creates a fake secret value: a table without arithmetic or
comparison metamethods, so doing maths or comparisons on it raises an error,
just like a real secret does. issecretvalue() recognises it.

Hosts add their own pieces with Mock.Extend(name, { globals = { ... },
install = fn, installUI = fn }): globals are cleared on every Install, and the
steps run at the end of Install / InstallUI, before the API is enforced.
]]
local Mock = {}
local API = require("wowmock.api")
local State = require("wowmock.state")
local World = require("wowmock.world")
local Items = require("wowmock.items")
local Quests = require("wowmock.quests")
local MinimapEngine = require("wowmock.minimap")
local ClientData = require("wowmock.clientdata")
Mock.API = API
Mock.State = State
Mock.ClientData = ClientData

local SecretMT = { __tostring = function() return "<secret>" end }

function Mock.Secret(value)
	return setmetatable({ secretValue = value }, SecretMT)
end

-- Concatenating secrets is allowed in the client and gives a secret string
-- of the joined values.
local function Plain(value)
	if type(value) == "table" and getmetatable(value) == SecretMT then return value.secretValue end
	return value
end
SecretMT.__concat = function(a, b)
	return Mock.Secret(tostring(Plain(a)) .. tostring(Plain(b)))
end

function Mock.IsSecret(value)
	return type(value) == "table" and getmetatable(value) == SecretMT
end

local function AnySecret(...)
	for i = 1, select("#", ...) do
		if Mock.IsSecret((select(i, ...))) then
			return true
		end
	end
	return false
end

-- Widgets ---------------------------------------------------------------------

local Methods = {}
local ObjectMT = {}
Mock.Methods = Methods

-- Regions that draw inside a frame and have no frame level of their own.
local REGION_TYPES = { Texture = true, Line = true, FontString = true, MaskTexture = true }

local registry -- all created objects, reset per Mock.Install()
-- The screen layout geometry reads (ScreenLayout), until something changes:
-- any widget call but a read, a new object, a frame step or Mock.Install.
local layoutCache
local function Relayout() layoutCache = nil end

--[[
Recorded calls. A widget keeps them in a flat log (obj.__log: method, argument
count, arguments, ...) until something reads obj.__calls, which turns the log
into the list of { method, args... } tables; later calls append to that list.
A table per call costs about three times the memory, and specs read the calls
of few widgets: a large spec records millions of calls.
]]
local function Record(self, name, ...)
	local calls = rawget(self, "__calls")
	if calls then
		calls[#calls + 1] = { name, ... }
		return
	end
	local log = rawget(self, "__log")
	if not log then
		log = { n = 0 }
		rawset(self, "__log", log)
	end
	local count, n = select("#", ...), log.n
	log[n + 1], log[n + 2] = name, count
	for i = 1, count do log[n + 2 + i] = (select(i, ...)) end
	log.n = n + 2 + count
end
Mock.Record = Record

local function Calls(obj)
	local calls, log = {}, rawget(obj, "__log")
	if log then
		local i = 1
		while i <= log.n do
			local count = log[i + 1]
			calls[#calls + 1] = { log[i], unpack(log, i + 2, i + 1 + count) }
			i = i + 2 + count
		end
		rawset(obj, "__log", nil)
	end
	rawset(obj, "__calls", calls)
	return calls
end

local function NewObject(objectType, parent, name)
	local obj = setmetatable({
		__type = objectType,
		__state = {
			shown = true,
			points = {},
			width = 0,
			height = 0,
			level = parent and parent.__state and (parent.__state.level + 1) or 0,
			parent = parent,
			scripts = {},
			events = {},
			name = name,
		},
	}, ObjectMT)
	registry[#registry + 1] = obj
	obj.__state.index = #registry
	Relayout()
	if parent and parent.__state then
		parent.__state.kids = parent.__state.kids or {}
		parent.__state.kids[obj] = true
	end
	if name then
		_G[name] = obj
	end
	return obj
end
Mock.NewObject = NewObject

-- Blizzard's secure code (secure delegates, engine updates simulated by specs)
-- runs untainted: the client accepts secrets and protected calls from it.
local untainted = 0
function Mock.RunUntainted(fn, ...)
	untainted = untainted + 1
	local results = { pcall(fn, ...) }
	untainted = untainted - 1
	if not results[1] then error(results[2], 0) end
	return unpack(results, 2, table.maxn(results))
end

function Mock.RunTainted(fn, ...)
	local previous = untainted
	untainted = 0
	local results = { pcall(fn, ...) }
	untainted = previous
	if not results[1] then error(results[2], 0) end
	return unpack(results, 2, table.maxn(results))
end

-- With Mock.collectErrors, errors go where the client sends them: to the
-- handler the addon set with seterrorhandler, and to Mock.errors. Without it
-- (the default) geterrorhandler is error, so specs fail at the first one.
-- A handler that chains to the one geterrorhandler gave it before
-- (Mock.ReportError, or error) reports the same error: it is recorded and
-- handled once, and an error inside the handler goes nowhere, as in the client.
local reporting = false
local function Report(err, entry)
	if reporting then return end
	reporting = true
	Mock.errors[#Mock.errors + 1] = entry
	if Mock.errorHandler then pcall(Mock.errorHandler, err) end
	reporting = false
end
function Mock.ReportError(err) Report(err, tostring(err)) end

-- Calls fn(...) as the client calls a script, timer or event handler: with
-- Mock.collectErrors an error goes to Mock.errors with its traceback and the
-- handler, and the caller carries on. Without it, errors raise as before.
-- Handlers Blizzard's code set (Mock.MarkSecure): they run untainted for any
-- caller, as the client runs its own secure handlers.
local secureFns = setmetatable({}, { __mode = "k" })
function Mock.MarkSecure(fn)
	if type(fn) == "function" then secureFns[fn] = true end
	return fn
end
function Mock.IsSecureHandler(fn) return secureFns[fn] == true end
local function Call(fn, ...)
	if secureFns[fn] and untainted == 0 then return Mock.RunUntainted(fn, ...) end
	return fn(...)
end

local function Dispatch(fn, ...)
	if not Mock.collectErrors then return Call(fn, ...) end
	local count, args = select("#", ...), { ... }
	local results = { xpcall(function() return Call(fn, unpack(args, 1, count)) end, function(err)
		Report(err, debug.traceback(tostring(err), 2))
	end) }
	if results[1] then return unpack(results, 2, table.maxn(results)) end
end

-- Like CreateSecureDelegate: `fn` runs untainted for every caller.
function Mock.SecureDelegate(fn)
	return function(...) return Mock.RunUntainted(fn, ...) end
end

-- Forbidden layout aspect (UntrustedLayoutScriptExecution). Regions get it
-- from DisableUntrustedLayoutScriptsTemplate at creation, from a native aura
-- container once it has a group, and from any ancestor that has it. Addon
-- code may only anchor or parent a region to one of these when the region
-- carries the aspect as well; their layout scripts (OnSizeChanged) never run.
local LAYOUT_ASPECT_TEMPLATE = "DisableUntrustedLayoutScriptsTemplate"
function Mock.HasLayoutAspect(obj)
	while type(obj) == "table" do
		local s = rawget(obj, "__state")
		if not s then return false end
		if s.layoutAspect then return true end
		obj = s.parent
	end
	return false
end
local function CheckLayoutAspect(self, relative, action)
	if untainted == 0 and Mock.HasLayoutAspect(relative) and not Mock.HasLayoutAspect(self) then
		error(action .. ": a region without forbidden layout aspects cannot inherit them"
			.. " (create it with " .. LAYOUT_ASPECT_TEMPLATE .. ")", 4)
	end
end

-- Test-only conveniences on mock objects. Addon code must never call them.
Mock.HELPERS = { GetAnchor = true, RunScript = true }
-- Intrinsic types whose Lua mixins come without a named template.
local INTRINSIC_MIXINS = { AuraContainer = true, EventFrame = true, DropdownButton = true }

-- A frame is protected explicitly (a Secure template) or implicitly, as the
-- parent of a protected frame (IsProtected: isProtected, isProtectedExplicitly).
local function Protected(obj)
	local s = obj.__state
	if s.protected then return true end
	for kid in pairs(s.kids or {}) do
		if Protected(kid) then return true end
	end
	return false
end
Mock.IsProtected = Protected

-- The addon to blame for a call: the innermost addon file (Loader.LoadToc)
-- on the Lua stack from `level`, else the addon loaded last.
local function BlamedAddon(level)
	while true do
		local info = debug.getinfo(level, "S")
		if not info then break end
		for _, addon in ipairs(Mock.addonDirs) do
			if info.source:sub(1, #addon.dir + 2) == "@" .. addon.dir .. "/" then return addon.name end
		end
		level = level + 1
	end
	local last = Mock.addonDirs[#Mock.addonDirs]
	return last and last.name or "UNKNOWN"
end

-- The path the client shows for a Lua chunk's source: files of an addon
-- Loader.LoadToc loaded are "Interface/AddOns/<addon>/<path in its folder>",
-- Blizzard's are their path from Interface/AddOns. Other sources keep Lua's
-- short form.
local function ClientPath(info)
	local source = info.source
	if source:sub(1, 1) == "@" then
		local path = source:sub(2)
		local best
		for _, addon in ipairs(Mock.addonDirs) do
			if path:sub(1, #addon.dir + 1) == addon.dir .. "/" and (not best or #addon.dir > #best.dir) then best = addon end
		end
		if best then return "Interface/AddOns/" .. best.name .. "/" .. path:sub(#best.dir + 2) end
		local blizzard = path:match("/(Interface/AddOns/.+)$")
		if blizzard then return blizzard end
	end
	return info.short_src
end
Mock.ClientPath = ClientPath

-- One line of debugstack, as Lua's traceback words it.
local function StackLine(info)
	if info.what == "tail" then return "(tail call): ?" end
	local where = info.what == "C" and "[C]" or ClientPath(info)
	local line = info.currentline > 0 and where .. ":" .. info.currentline .. ":" or where .. ":"
	if info.what == "main" then return line .. " in main chunk" end
	if info.name then return line .. " in function '" .. info.name .. "'" end
	if info.what == "C" then return line .. " ?" end
	return line .. " in function <" .. where .. ":" .. info.linedefined .. ">"
end

-- debugstack(thread?, start?, count1?, count2?): the call stack from `start`
-- (1, the function that calls debugstack), the first count1 (12) and the
-- last count2 (10) lines with "..." between, each ending in a newline.
-- Stand-ins: the client's exact line format (Lua's traceback lines here) and,
-- with a thread, start 1 is the thread's innermost function.
local function DebugStack(...)
	local thread, start, count1, count2
	if type((...)) == "thread" then
		thread, start, count1, count2 = ...
	else
		start, count1, count2 = ...
	end
	start, count1, count2 = start or 1, count1 or 12, count2 or 10
	local lines = {}
	local level = thread and start - 1 or start + 1
	while true do
		local info
		if thread then info = debug.getinfo(thread, level, "Sln") else info = debug.getinfo(level, "Sln") end
		if not info then break end
		lines[#lines + 1] = StackLine(info)
		level = level + 1
	end
	if #lines > count1 + count2 then
		local kept = {}
		for i = 1, count1 do kept[#kept + 1] = lines[i] end
		kept[#kept + 1] = "..."
		for i = #lines - count2 + 1, #lines do kept[#kept + 1] = lines[i] end
		lines = kept
	end
	return #lines > 0 and table.concat(lines, "\n") .. "\n" or ""
end
Mock.DebugStack = DebugStack

-- Like the client, a protected call from addon code on a protected frame in
-- combat is dropped: logged in Mock.blockedCalls ({ addon, call, stack }) and
-- ADDON_ACTION_BLOCKED fired. Mock.raiseBlockedCalls raises an error instead.
local function BlockCall(self, objectType, key)
	if Mock.raiseBlockedCalls then
		error(string.format("%s:%s is protected and blocked in combat", objectType, key), 4)
	end
	local addon, call = BlamedAddon(4), (self.__state.name or objectType) .. ":" .. key .. "()"
	Mock.blockedCalls[#Mock.blockedCalls + 1] = { addon = addon, call = call, stack = debug.traceback("", 4) }
	Mock.FireEvent("ADDON_ACTION_BLOCKED", addon, call)
end

-- Raises for a call the client refuses; returns true for one it drops.
local function CheckMethod(self, key, ...)
	local objectType = rawget(self, "__type")
	-- Native aura buttons deny tainted access while aura data is secret
	-- (Enum.ScriptObjectAccessRestriction.DenyTaintedAccessWhenAurasAreSecret).
	if Mock.aurasSecret and untainted == 0 and self.__state.auraRestricted then
		error(string.format("calling '%s' on bad self (Attempt to access forbidden object from code tainted by an AddOn)",
			key), 3)
	end
	local def, modelled = API.Method(objectType, key)
	if def then
		-- (Mock.Install sizes its first frames before it defines InCombatLockdown.)
		if def.protected and untainted == 0 and InCombatLockdown and InCombatLockdown() and Protected(self) then
			BlockCall(self, objectType, key)
			return true
		end
		API.CheckArgs(objectType, key, def, Mock.IsSecret, untainted > 0, ...)
	elseif modelled and not Mock.HELPERS[key] then
		local templated = self.__state.template or INTRINSIC_MIXINS[objectType]
		if not (templated and API.LuaMethod(key)) then
			error(string.format("%s:%s is not a documented method%s", objectType, key,
				API.LuaMethod(key) and " (it needs a template providing " .. API.LuaMethod(key) .. ")" or ""), 3)
		end
	end
end

-- Methods the mock implemented after v0.1.8 that only recorded calls before.
-- Their calls stay recorded in __calls, so specs that read them keep working.
local STILL_RECORDED = {}
for name in ([[AddDoubleLine AddLine AddMaskTexture ClearLines CreateMaskTexture EnableMouse EnableMouseMotion EnableMouseWheel
	RemoveMaskTexture Resume SetCountdownFont SetEdgeColor SetEdgeScale SetEdgeTexture SetFillStyle
	SetHideCountdownNumbers SetHorizTile SetIgnoreParentScale SetMaxLines SetMultiLine SetNonSpaceWrap
	SetPaused SetRotatesTexture SetShadowColor SetShadowOffset SetSnapToPixelGrid SetSpacing SetSwipeColor
	SetOwner SetSwipeTexture SetTexelSnappingBias SetTextInsets SetThickness SetThumbTexture SetTimeFromEnd
	SetTimeSpan SetVertTile SetWordWrap RegisterForClicks RegisterForDrag SetChecked SetHitRectInsets SetMovable
	StartMoving StopMovingOrSizing SetMotionScriptsWhileDisabled SetMouseClickEnabled SetMouseMotionEnabled Click
	SetDrawLayer SetID SetMaskTexture SetTextToFit]]):gmatch("%a+") do
	STILL_RECORDED[name] = true
end

-- Widget method calls, counted once a spec asks (Mock.CountCalls) and priced
-- on debugprofilestop (Mock.CountedClock). Mock.Install stops both.
local callCounts, msPerCall, countedMs = nil, nil, 0
local function CountCall(self, key)
	if callCounts then
		callCounts.total = callCounts.total + 1
		callCounts.methods[key] = (callCounts.methods[key] or 0) + 1
		callCounts.widgets[self] = (callCounts.widgets[self] or 0) + 1
	end
	if msPerCall then countedMs = countedMs + msPerCall end
end

-- Starts counting widget method calls from zero and returns the counts:
-- { total = n, methods = { [name] = n }, widgets = { [widget] = n } }.
-- Only calls through a widget count, not the mock's own work.
function Mock.CountCalls()
	callCounts = { total = 0, methods = {}, widgets = setmetatable({}, { __mode = "k" }) }
	return callCounts
end

-- Makes debugprofilestop advance by `ms` (default 0.003, about a client
-- engine call) for each widget method call from now on, on top of the mock
-- clock. Lua costs nothing, so a perf budget reads the same on every machine.
function Mock.CountedClock(ms)
	assert(ms == nil or type(ms) == "number" and ms >= 0, "Mock.CountedClock([msPerCall])")
	msPerCall = ms or 0.003
end

-- One checked entry point per method name: the explicit implementation, or
-- for any other method, record the call.
local wrappers = {}
local function Wrapped(key)
	local wrapper = wrappers[key]
	if not wrapper then
		local reads = key:find("^Get") or key:find("^Is") or key:find("^Has") or key:find("^Can")
		wrapper = function(self, ...)
			if not reads then Relayout() end
			if CheckMethod(self, key, ...) then return end
			if callCounts or msPerCall then CountCall(self, key) end
			local impl = Methods[key]
			if impl and not STILL_RECORDED[key] then return impl(self, ...) end
			Record(self, key, ...)
			if impl then return impl(self, ...) end
		end
		wrappers[key] = wrapper
	end
	return wrapper
end

-- Whether every template in a comma-separated list, and every template those
-- inherit, was built from XML the mock loaded (Mock.xmlTemplates).
local function XmlTemplates(list)
	for part in list:gmatch("[^,%s]+") do
		local xml = Mock.xmlTemplates[part]
		if not (xml and Mock.templates[part] == xml.build and XmlTemplates(xml.inherits)) then return false end
	end
	return true
end

-- Whether a modelled object has the method `key`, as the client answers a
-- read: documented for its type, or a Lua mixin method its template brings.
-- Templates built from loaded XML copy their mixins onto the frame, so a
-- mixin method read that reaches here is one none of them defines. Other
-- templates may bring any Blizzard mixin method. Unmodelled mock objects
-- have every method.
local function HasMethod(obj, key)
	if Mock.HELPERS[key] then return true end
	local objectType = rawget(obj, "__type")
	local def, modelled = API.Method(objectType, key)
	if def or not modelled then return true end
	if INTRINSIC_MIXINS[objectType] then return API.LuaMethod(key) ~= nil end
	local template = (rawget(obj, "__state") or {}).template
	if not template or XmlTemplates(template) then return false end
	return API.LuaMethod(key) ~= nil
end

ObjectMT.__index = function(obj, key)
	if key == "__calls" then return Calls(obj) end
	if type(key) ~= "string" then return nil end
	if not Methods[key] then
		-- Strict objects behave like real frames for unknown keys (nil), for code
		-- that probes optional fields like frame.Health, and keep their
		-- documented methods (Blizzard_Menu calls GetWindow on its owner).
		if rawget(obj, "__strict") then
			if not API.Method(rawget(obj, "__type"), key) then return nil end
		-- Widget methods are PascalCase; lowercase keys are addon fields
		-- (frame.anchor, a heal prediction calculator's values), nil until set.
		elseif key:find("^%l") then
			return nil
		end
	end
	-- Probes for methods other addons add (ElvUI's frame.StripTextures) or a
	-- template's (frame.SetBackdrop) read nil, as in the client.
	if not HasMethod(obj, key) then return nil end
	return Wrapped(key)
end

-- The client's getmetatable(frame) gives a metatable whose __index is a table
-- of methods, and Blizzard_Menu's Compositor indexes it. The mock's __index is
-- a function, so getmetatable answers with this view of it (each method
-- checked when called), and setmetatable with the view puts ObjectMT back.
local rawGetMetatable, rawSetMetatable = getmetatable, setmetatable
local ClientMT = {
	__index = rawSetMetatable({}, {
		__index = function(_, key)
			if type(key) == "string" and key:find("^%u") then return Wrapped(key) end
		end,
	}),
}
Mock.ClientMT = ClientMT

function Mock.GetMetatable(value)
	local metatable = rawGetMetatable(value)
	if metatable == ObjectMT then return ClientMT end
	return metatable
end

function Mock.SetMetatable(value, metatable)
	return rawSetMetatable(value, metatable == ClientMT and ObjectMT or metatable)
end

function Methods:GetObjectType() return self.__type end
function Methods:IsObjectType(t)
	local objectType = self.__type
	while objectType do
		if objectType == t then return true end
		objectType = API.PARENTS[objectType]
	end
	return false
end
function Methods:GetName() return self.__state.name end
-- The client's name for a region in errors and tools, never nil: its global
-- name, else its parent's debug name and the key that holds it
-- ("Minimap.ZoomIn"), else its parent's and a hex number. Stand-in: the client
-- puts the object's address there, the mock its creation index (stable across runs).
function Methods:GetDebugName()
	local state = self.__state
	if state.name then return state.name end
	local parent = state.parent
	local parentName = type(parent) == "table" and parent.__state and Methods.GetDebugName(parent) or ""
	if parentName ~= "" then
		local keys = {}
		for key, value in pairs(parent) do
			if value == self and type(key) == "string" and key:sub(1, 2) ~= "__" then keys[#keys + 1] = key end
		end
		table.sort(keys)
		if keys[1] then return parentName .. "." .. keys[1] end
		return string.format("%s.%x", parentName, state.index or 0)
	end
	return string.format("%x", state.index or 0)
end
-- Textures snap their edges to device pixels unless SetSnapToPixelGrid(false).
function Methods:SetSnapToPixelGrid(snap) self.__state.snapToPixelGrid = snap == true end
function Methods:IsSnappingToPixelGrid() return self.__state.snapToPixelGrid ~= false end
function Methods:SetTexelSnappingBias(bias) self.__state.texelSnappingBias = bias end
function Methods:GetTexelSnappingBias() return self.__state.texelSnappingBias or 0 end
-- A texture turns its texture coordinates counterclockwise around the point
-- ({ x, y } fractions of what it shows, its centre when nil).
function Methods:SetRotation(radians, normalizedRotationPoint)
	self.__state.rotation, self.__state.rotationPoint = radians, normalizedRotationPoint
end
function Methods:GetRotation() return self.__state.rotation or 0, self.__state.rotationPoint end
function Methods:GetFrameRef(label) return self.__state.frameRefs and self.__state.frameRefs[label] end

-- A handler untainted code sets is secure (Mock.MarkSecure).
function Methods:SetScript(name, fn)
	if untainted > 0 then Mock.MarkSecure(fn) end
	self.__state.scripts[name] = fn
end
function Methods:GetScript(name) return self.__state.scripts[name] end
-- Whether the widget type supports a handler: the mock lets every type take
-- any On* script, so any handler name answers true.
function Methods:HasScript(name) return type(name) == "string" and name:match("^On%u") ~= nil end
function Methods:HookScript(name, fn)
	local previous = self.__state.scripts[name]
	-- The hooked handler keeps its own taint; the hook runs as its hooker's.
	local hook = function(...)
		if previous then
			Call(previous, ...)
		end
		fn(...)
	end
	if untainted > 0 then Mock.MarkSecure(hook) end
	self.__state.scripts[name] = hook
end
-- An intrinsic's handlers with intrinsicOrder (wowmock/xml.lua) run before
-- or after the frame's own, which SetScript doesn't replace.
local function RunScriptNow(self, name, ...)
	local wrapper = self.__state.secureWrappers and self.__state.secureWrappers[name]
	if wrapper then Mock.RunRestrictedSnippet(wrapper.header, wrapper.body, self, ...) end
	local intrinsic = self.__state.intrinsicScripts and self.__state.intrinsicScripts[name] or {}
	if intrinsic.precall then Mock.RunTainted(Dispatch, intrinsic.precall, self, ...) end
	local fn = self.__state.scripts[name]
	if not intrinsic.postcall then
		if fn then return Mock.RunTainted(Dispatch, fn, self, ...) end
		return
	end
	if fn then Mock.RunTainted(Dispatch, fn, self, ...) end
	Mock.RunTainted(Dispatch, intrinsic.postcall, self, ...)
end
-- OnLoad scripts running: size changes in them wait for the layout pass.
local loading = 0
function Methods:RunScript(name, ...)
	if name ~= "OnLoad" then return RunScriptNow(self, name, ...) end
	loading = loading + 1
	local results = { pcall(RunScriptNow, self, name, ...) }
	loading = loading - 1
	if not results[1] then error(results[2], 0) end
	return unpack(results, 2, table.maxn(results))
end

function Methods:Show()
	local changed = not self.__state.shown
	self.__state.shown = true
	if changed then self:RunScript("OnShow") end
end
function Methods:Hide()
	local changed = self.__state.shown
	self.__state.shown = false
	if changed then self:RunScript("OnHide") end
end
-- A secret argument gives the region a secret shown state (the Shown
-- secret aspect): IsShown and IsVisible then return secrets too.
function Methods:SetShown(shown)
	if Mock.IsSecret(shown) then self.__state.shown = shown
	elseif shown then self:Show()
	else self:Hide() end
end
function Methods:IsShown() return self.__state.shown end
local function RolesetFiltered(self)
	for _, name in ipairs(self.__state.rolesets or {}) do
		if name == "alwaysBlocked" then return true end
	end
	return false
end

function Methods:IsVisible()
	local shown = self:IsShown()
	if Mock.IsSecret(shown) then return Mock.Secret(shown.secretValue) end
	if RolesetFiltered(self) then return false end
	local parent = self:GetParent()
	return shown and (not parent or parent:IsVisible())
end

function Methods:SetRolesets(names)
	local rolesets = {}
	for name in (names or ""):gmatch("[^,]+") do rolesets[#rolesets + 1] = name end
	self.__state.rolesets = rolesets
end

function Methods:GetRolesetNames()
	local rolesets = self.__state.rolesets
	if not rolesets or #rolesets == 0 then return { "roleless" } end
	local copy = {}
	for index, name in ipairs(rolesets) do copy[index] = name end
	return copy
end

function Methods:IsRolesetFiltered()
	return RolesetFiltered(self)
end

-- A child's level under a parent at `level`: the same with useParentLevel
-- (SetUsingParentLevel), else one above.
local function ChildLevel(child, level)
	return child.__state.usingParentLevel and level or level + 1
end

function Methods:SetParent(parent)
	CheckLayoutAspect(self, parent, "SetParent")
	local previous = self.__state.parent
	if previous and previous.__state and previous.__state.kids then previous.__state.kids[self] = nil end
	if parent and parent.__state then
		parent.__state.kids = parent.__state.kids or {}
		parent.__state.kids[self] = true
	end
	self.__state.parent = parent
	Relayout()
	-- Like the client, a reparented frame moves to its new parent's level + 1
	-- (its level when it uses its parent's level).
	local level = parent and rawget(parent, "__state") and parent.__state.level
	if level and not self.__state.fixedLevel and not REGION_TYPES[self.__type] then
		Methods.SetFrameLevel(self, ChildLevel(self, level))
	end
end
function Methods:GetParent() return self.__state.parent end

local function Resize(self, width, height)
	local s = self.__state
	local changed = s.width ~= width or s.height ~= height
	s.width, s.height = width, height
	Relayout()
	if not changed or Mock.HasLayoutAspect(self) then return end
	-- Like the client's layout pass, a size set while frames load (OnLoad)
	-- reaches OnSizeChanged at the next frame step (Mock.LayoutPass).
	if loading > 0 then
		s.sizePending = true
	elseif s.scripts.OnSizeChanged then
		Dispatch(s.scripts.OnSizeChanged, self, width, height)
	end
end
-- Test helper: dimensions the engine gives a frame (e.g. secret ones from
-- anchoring), bypassing the addon-facing SetSize checks.
function Mock.SetEngineSize(obj, width, height)
	Resize(obj, width, height)
end
local function CheckTextureDimensions(self, ...)
	if self.__type == "Texture" then
		assert(not AnySecret(...), "Texture dimensions require untainted execution for secret values")
	end
end
function Methods:SetSize(width, height)
	CheckTextureDimensions(self, width, height)
	Resize(self, width, height)
end
function Methods:SetWidth(width)
	CheckTextureDimensions(self, width)
	Resize(self, width, self.__state.height)
end
function Methods:SetHeight(height)
	CheckTextureDimensions(self, height)
	Resize(self, self.__state.width, height)
end
-- The sides of a region's anchors: { x = { L = true, ... }, y = { T = true, ... } }.
local X_SIDES = { LEFT = "L", TOPLEFT = "L", BOTTOMLEFT = "L", RIGHT = "R", TOPRIGHT = "R", BOTTOMRIGHT = "R" }
local Y_SIDES = { TOP = "T", TOPLEFT = "T", TOPRIGHT = "T", BOTTOM = "B", BOTTOMLEFT = "B", BOTTOMRIGHT = "B" }
-- Whether the anchors set the width and the height: two anchors on different
-- sides (or the centre) of that axis, or SetAllPoints.
local function AnchoredAxes(self)
	local xs, ys, nx, ny = {}, {}, 0, 0
	for _, p in ipairs(self.__state.points) do
		if p[1] == "ALL" then return true, true end
		local x, y = X_SIDES[p[1]] or "C", Y_SIDES[p[1]] or "M"
		if not xs[x] then xs[x], nx = true, nx + 1 end
		if not ys[y] then ys[y], ny = true, ny + 1 end
	end
	return nx > 1, ny > 1
end
Mock.AnchoredAxes = AnchoredAxes
local ScreenRect
-- Like the client, a size the anchors set wins over the stored one.
function Methods:GetSize()
	local s = self.__state
	local byWidth, byHeight = AnchoredAxes(self)
	if not (byWidth or byHeight) then return s.width, s.height end
	local left, _, width, height = ScreenRect(self)
	if not left then return s.width, s.height end
	return byWidth and width or s.width, byHeight and height or s.height
end
function Methods:GetWidth() return (Methods.GetSize(self)) end
function Methods:GetHeight() return select(2, Methods.GetSize(self)) end
function Methods:SetScale(scale)
	self.__state.scale = scale
	Relayout()
end
function Methods:GetScale() return self.__state.scale or 1 end
-- Like the client: the own scale times every parent's, up to a region that
-- ignores its parent's scale.
function Methods:GetEffectiveScale()
	local scale, node = 1, self
	while type(node) == "table" and rawget(node, "__state") do
		scale = scale * (node.__state.scale or 1)
		if node.__state.ignoreParentScale then break end
		node = node.__state.parent
	end
	return scale
end
function Methods:SetIgnoreParentScale(ignore) self.__state.ignoreParentScale = ignore == true end
function Methods:IsIgnoringParentScale() return self.__state.ignoreParentScale == true end

-- Like the client, anchors accept a region's global name for the relative region.
local function Relative(relativeTo)
	if type(relativeTo) ~= "string" then return relativeTo end
	local region = rawget(_G, relativeTo)
	if type(region) ~= "table" or not rawget(region, "__state") then
		error("SetPoint: unknown region '" .. relativeTo .. "'", 3)
	end
	return region
end

function Methods:SetPoint(point, relativeTo, relativePoint, x, y)
	if type(relativeTo) == "number" then
		relativeTo, relativePoint, x, y = nil, point, relativeTo, relativePoint
	end
	relativeTo = Relative(relativeTo)
	CheckLayoutAspect(self, relativeTo, "SetPoint")
	local points = self.__state.points
	for i, p in ipairs(points) do
		if p[1] == point then
			table.remove(points, i)
			break
		end
	end
	points[#points + 1] = { point, relativeTo, relativePoint or point, x or 0, y or 0 }
	Relayout()
end
function Methods:SetAllPoints(relativeTo)
	relativeTo = Relative(relativeTo)
	CheckLayoutAspect(self, relativeTo, "SetAllPoints")
	self.__state.points = { { "ALL", relativeTo } }
	Relayout()
end
-- A line's ends anchor like points: relativePoint on relativeTo (its parent
-- when nil), moved by the offset. ClearAllPoints drops them.
for _, name in ipairs({ "Start", "End" }) do
	local key = name:lower() .. "Point"
	Methods["Set" .. name .. "Point"] = function(self, relativePoint, relativeTo, x, y)
		relativeTo = Relative(relativeTo)
		CheckLayoutAspect(self, relativeTo, "Set" .. name .. "Point")
		self.__state[key] = { relativePoint, relativeTo, x or 0, y or 0 }
	end
	Methods["Get" .. name .. "Point"] = function(self)
		local anchor = self.__state[key]
		if anchor then return anchor[1], anchor[2] or self.__state.parent, anchor[3], anchor[4] end
	end
end
-- Like the client, a line is 1 unit thick until SetThickness.
function Methods:SetThickness(thickness) self.__state.thickness = thickness end
function Methods:GetThickness() return self.__state.thickness or 1 end
function Methods:ClearAllPoints()
	self.__state.points, self.__state.startPoint, self.__state.endPoint = {}, nil, nil
	Relayout()
end
function Methods:GetNumPoints() return #self.__state.points end
-- Like the client, an anchor without a relative region is on the parent.
function Methods:GetPoint(index)
	local p = self.__state.points[index or 1]
	if p then
		return p[1], p[2] or self.__state.parent, p[3], p[4], p[5]
	end
end
-- Test helper: the anchor entry for a given point name.
function Methods:GetAnchor(point)
	for _, p in ipairs(self.__state.points) do
		if p[1] == point then
			return p
		end
	end
end

-- Like the client, a changed level re-levels the frame's children above it,
-- except frames with a fixed level (and what they hold).
local function RelevelChildren(frame)
	for child in pairs(frame.__state.kids or {}) do
		if not child.__state.fixedLevel and child.__state.parent == frame then
			child.__state.level = ChildLevel(child, frame.__state.level)
			RelevelChildren(child)
		end
	end
end
function Methods:SetFrameLevel(level)
	local changed = self.__state.level ~= level
	self.__state.level = level
	if changed then RelevelChildren(self) end
end
function Methods:SetFixedFrameLevel(fixed) self.__state.fixedLevel = fixed == true end
function Methods:SetUsingParentLevel(using)
	self.__state.usingParentLevel = using == true
	local parent = self.__state.parent
	local level = parent and rawget(parent, "__state") and parent.__state.level
	if level and not self.__state.fixedLevel then Methods.SetFrameLevel(self, ChildLevel(self, level)) end
end
function Methods:IsUsingParentLevel() return self.__state.usingParentLevel == true end
function Methods:SetFrameStrata(strata) self.__state.strata = strata end
function Methods:SetFixedFrameStrata(fixed) self.__state.fixedStrata = fixed == true end
-- Button texture slots: an asset path (or Set<Slot>Atlas's atlas) fills the
-- slot's own child texture, a texture object takes the slot over. Get
-- returns the slot's texture. The highlight slot keeps its blend mode.
for _, slot in ipairs({ "Normal", "Pushed", "Highlight", "Disabled" }) do
	local key = slot:lower() .. "Texture"
	local function SlotTexture(self)
		local texture = self.__state[key]
		if not texture then
			texture = Methods.CreateTexture(self, nil, slot == "Highlight" and "HIGHLIGHT" or "ARTWORK")
			texture:SetAllPoints(self)
			self.__state[key] = texture
		end
		return texture
	end
	Methods["Set" .. slot .. "Texture"] = function(self, asset, blendMode)
		if type(asset) == "table" then
			self.__state[key] = asset
		else
			SlotTexture(self):SetTexture(asset)
		end
		if blendMode then Methods.SetBlendMode(self.__state[key], blendMode) end
	end
	Methods["Set" .. slot .. "Atlas"] = function(self, atlas, blendMode)
		local texture = SlotTexture(self)
		texture:SetAtlas(atlas)
		if blendMode then Methods.SetBlendMode(texture, blendMode) end
	end
	Methods["Get" .. slot .. "Texture"] = function(self) return self.__state[key] end
	Methods["Clear" .. slot .. "Texture"] = function(self) self.__state[key] = nil end
end
function Methods:SetFontString(fontString) self.__state.fontString = fontString end
function Methods:GetFontString() return self.__state.fontString end
-- A button's font objects by state (names or font objects): its font string
-- takes the disabled one while the button is disabled, else the normal one.
-- The highlight font, for mouse over, is only kept.
local function ApplyButtonFont(self)
	local fs = self.__state.fontString
	local font = self.__state.disabled and self.__state.disabledFont or self.__state.normalFont
	if fs and font then fs.__state.fontObject = font end
end
local function FontObjectOf(font)
	if type(font) == "string" then return rawget(_G, font) end
	return font
end
function Methods:SetNormalFontObject(font) self.__state.normalFont = font; ApplyButtonFont(self) end
function Methods:GetNormalFontObject() return FontObjectOf(self.__state.normalFont) end
function Methods:SetDisabledFontObject(font) self.__state.disabledFont = font; ApplyButtonFont(self) end
function Methods:GetDisabledFontObject() return FontObjectOf(self.__state.disabledFont) end
function Methods:SetHighlightFontObject(font) self.__state.highlightFont = font end
function Methods:GetHighlightFontObject() return FontObjectOf(self.__state.highlightFont) end
-- Buttons, sliders and edit boxes start enabled, as in the client; a change
-- runs OnEnable or OnDisable.
local function SetEnabled(self, enabled)
	local changed = (self.__state.disabled == true) == (enabled and true or false)
	self.__state.disabled = not enabled
	ApplyButtonFont(self)
	if changed then Methods.RunScript(self, enabled and "OnEnable" or "OnDisable") end
end
function Methods:SetEnabled(enabled) Record(self, "SetEnabled", enabled); SetEnabled(self, enabled) end
function Methods:Enable() Record(self, "Enable"); SetEnabled(self, true) end
function Methods:Disable() Record(self, "Disable"); SetEnabled(self, false) end
function Methods:IsEnabled() return self.__state.disabled ~= true end
function Methods:LockHighlight() self.__state.highlightLocked = true end
function Methods:UnlockHighlight() self.__state.highlightLocked = false end
-- Screen geometry from the anchors, through wowproof's layout, in the
-- region's own scale. The client measures from the bottom left of the screen
-- (UIParent's size, 1920x1080 while it has none); nil while unanchored.
Mock.SCREEN = { width = 1920, height = 1080 }
-- One layout of the current anchors, with the screen height. Resolve many
-- rects on one layout: it keeps what it resolved.
local function NewScreenLayout()
	local Layout = require("wowproof.layout")
	local adapter = require("wowproof.adapters.mock_state")({
		isSecret = Mock.IsSecret,
		reveal = function(value) return value.secretValue end,
		objects = function() return registry end,
		globals = _G,
	})
	local width, height = UIParent.__state.width, UIParent.__state.height
	if width == 0 or height == 0 then width, height = Mock.SCREEN.width, Mock.SCREEN.height end
	return Layout.New(adapter, { width = width, height = height }), height
end
local function ScreenLayout()
	if not layoutCache then layoutCache = { NewScreenLayout() } end
	return layoutCache[1], layoutCache[2]
end
Mock.ScreenLayout = ScreenLayout

-- A region's rect on `layout` in screen units from the bottom left, and its
-- scale; nil while unanchored.
local function LayoutRect(layout, height, region)
	-- Like the client, geometry ignores what animations draw.
	local rect = layout:StaticRect(region)
	if not rect then return nil end
	return rect.left, height - rect.top - rect.height, rect.width, rect.height, layout:Scale(region)
end
Mock.LayoutRect = LayoutRect

function ScreenRect(region)
	local layout, screenHeight = ScreenLayout()
	local left, bottom, width, height, scale = LayoutRect(layout, screenHeight, region)
	if not left then return nil end
	return left / scale, bottom / scale, width / scale, height / scale
end

function Methods:GetRect() return ScreenRect(self) end
function Methods:GetLeft()
	local left = ScreenRect(self)
	return left
end
function Methods:GetRight()
	local left, _, width = ScreenRect(self)
	return left and left + width
end
function Methods:GetBottom()
	local _, bottom = ScreenRect(self)
	return bottom
end
function Methods:GetTop()
	local _, bottom, _, height = ScreenRect(self)
	return bottom and bottom + height
end
-- Specs may pin a centre (__state.center); otherwise it comes from the anchors.
function Methods:GetCenter()
	local center = self.__state.center
	if center then return center[1], center[2] end
	local left, bottom, width, height = ScreenRect(self)
	if left then return left + width / 2, bottom + height / 2 end
end
function Methods:IsProtected() return Protected(self), self.__state.protected == true end
-- Secret and forbidden aspects (Enum.SecretAspect, Enum.ForbiddenAspect
-- flags) are kept, not enforced. No mock object is explicitly forbidden.
function Methods:AddSecretAspect(aspect)
	self.__state.secretAspects = Mock.BIT.bor(self.__state.secretAspects or 0, aspect)
end
function Methods:HasSecretAspect(aspect)
	return Mock.BIT.band(self.__state.secretAspects or 0, aspect) ~= 0
end
function Methods:AddForbiddenAspects(aspects)
	self.__state.forbiddenAspects = Mock.BIT.bor(self.__state.forbiddenAspects or 0, aspects)
end
-- The forbidden aspects a region gets from itself and its ancestors.
function Methods:GetInheritableForbiddenAspects()
	local aspects, obj = 0, self
	while obj do
		aspects = Mock.BIT.bor(aspects, obj.__state.forbiddenAspects or 0)
		obj = obj.__state.parent
	end
	return aspects
end
function Methods:IsForbidden() return false end
function Methods:SetAttribute(name, value)
	self.__state.attributes = self.__state.attributes or {}
	self.__state.attributes[name] = value
	-- Every set, also of the same value: Blizzard's UIParentPanelManager sets
	-- ("panel-update", true) for each panel update and relies on the handler.
	self:RunScript("OnAttributeChanged", name, value)
end
function Methods:SetAttributeNoHandler(name, value)
	self.__state.attributes = self.__state.attributes or {}
	self.__state.attributes[name] = value
end
function Methods:GetAttribute(name) return self.__state.attributes and self.__state.attributes[name] end
-- A frame's child frames (GetChildren) or its own regions (GetRegions), in
-- the order they were made.
local function Kids(self, regions)
	local kids = {}
	for _, obj in ipairs(registry) do
		if obj.__state.parent == self and (REGION_TYPES[obj.__type] == true) == regions then kids[#kids + 1] = obj end
	end
	return unpack(kids)
end
function Methods:GetChildren() return Kids(self, false) end
function Methods:GetRegions() return Kids(self, true) end
function Methods:GetFrameLevel() return self.__state.level end
-- A frame's number (XML id=), 0 until set.
function Methods:SetID(id) self.__state.id = id end
function Methods:GetID() return self.__state.id or 0 end

function Methods:SetAlpha(alpha)
	assert(Mock.IsSecret(alpha) or type(alpha) == "number", "alpha must be numeric")
	self.__state.alpha = alpha
	-- A texture keeps one alpha: SetAlpha also replaces the vertex colour's.
	local color = self.__state.vertexColor
	if color and self.__type == "Texture" then color[4] = alpha end
	Record(self, "SetAlpha", alpha)
end
local function BelowSecretAlpha(self)
	local parent = self.__state.parent
	while parent do
		if parent.__state and Mock.IsSecret(parent.__state.alpha) then return true end
		parent = parent.__state and parent.__state.parent
	end
	return false
end
-- Observed in game (Forever, October 2026): a region's own secret alpha, and
-- any alpha below a secret alpha, reads back secret.
function Methods:GetAlpha()
	local alpha = self.__state.alpha
	if alpha == nil then alpha = 1 end
	if BelowSecretAlpha(self) and not Mock.IsSecret(alpha) then return Mock.Secret(alpha) end
	return alpha
end
-- Observed in game (Forever, October 2026), unlike its documented secret
-- aspect: while any alpha in the parent chain is secret, the client withholds
-- the effective alpha and returns nil.
function Methods:GetEffectiveAlpha()
	local own = self:GetAlpha()
	if own == nil or Mock.IsSecret(own) then return nil end
	local parent = not self.__state.ignoreParentAlpha and self:GetParent()
	if not parent then return own end
	local inherited = parent:GetEffectiveAlpha()
	if inherited == nil then return nil end
	return own * inherited
end
function Methods:SetIgnoreParentAlpha(ignore) self.__state.ignoreParentAlpha = ignore end
function Methods:SetModelAlpha(alpha)
	assert(Mock.IsSecret(alpha) or type(alpha) == "number",
		"bad argument #1 to 'SetModelAlpha' (Usage: self:SetModelAlpha(alpha))")
	self.__state.modelAlpha = alpha
	Record(self, "SetModelAlpha", alpha)
end
function Methods:SetAlphaFromBoolean(value, ifTrue, ifFalse)
	assert(Mock.IsSecret(value) or type(value) == "boolean", "value must be a boolean")
	Record(self, "SetAlphaFromBoolean", value, ifTrue, ifFalse)
	-- Model native selection, retaining the alpha's secrecy for the next
	-- native call. Tests alone may inspect secretValue as an engine oracle.
	local boolean = value
	if Mock.IsSecret(value) then boolean = value.secretValue end
	local alpha
	if boolean then alpha = ifTrue else alpha = ifFalse end
	if AnySecret(value, ifTrue, ifFalse) then
		if Mock.IsSecret(alpha) then alpha = alpha.secretValue end
		alpha = Mock.Secret(alpha)
	end
	self:SetAlpha(alpha)
end

function Methods:CreateTexture(name, layer, template, sublevel)
	local t = NewObject("Texture", self, name)
	t.__state.layer, t.__state.sublevel = layer, sublevel
	Mock.ApplyRegionTemplates(t, template)
	return t
end
function Methods:CreateMaskTexture(name, layer, template, sublevel)
	local mask = NewObject("MaskTexture", self, name)
	mask.__state.layer, mask.__state.sublevel = layer, sublevel
	Mock.ApplyRegionTemplates(mask, template)
	return mask
end
function Methods:CreateLine(name, layer, template, sublevel)
	local line = NewObject("Line", self, name)
	line.__state.layer, line.__state.sublevel = layer, sublevel
	Mock.ApplyRegionTemplates(line, template)
	return line
end
function Methods:SetDrawLayer(layer, sublevel)
	self.__state.layer, self.__state.sublevel = layer, sublevel
end
-- Regions made without a layer draw on ARTWORK, like the client's.
function Methods:GetDrawLayer() return self.__state.layer or "ARTWORK", self.__state.sublevel or 0 end
function Methods:CreateFontString(name, layer, inherits)
	local fs = NewObject("FontString", self, name)
	fs.__state.layer = layer
	if type(inherits) == "string" then
		Mock.ApplyRegionTemplates(fs, inherits)
	else
		fs.__state.fontObject = inherits
	end
	return fs
end
function Methods:Play() Record(self, "Play"); self.__state.playing = true end
function Methods:Stop() Record(self, "Stop"); self.__state.playing = false end
function Methods:IsPlaying() return self.__state.playing == true end
function Methods:Pause()
	self.__state.paused = true
	-- A paused cooldown stops at this time (Methods:Resume).
	self.__state.pausedAt = self.__state.pausedAt or Mock.time
end
-- Animation groups and animations on the mock clock (wowmock/animation.lua).
require("wowmock.animation")(Mock)

-- StatusBar
function Methods:GetStatusBarTexture()
	if not self.__state.fill then
		self.__state.fill = NewObject("Texture", self)
	end
	return self.__state.fill
end
function Methods:SetStatusBarTexture(texture)
	Record(self, "SetStatusBarTexture", texture)
	self.__state.texture = texture
	return true
end
-- A bar with SetTimerDuration runs from 0 to the duration's length and shows
-- the elapsed time, or the remaining time with StatusBarTimerDirection
-- RemainingTime, at the mock clock's time. Returns nil without a timer.
function Mock.TimerValues(bar)
	local timer = bar.__state.timer
	if not timer then return nil end
	local duration = timer.duration and timer.duration.__state or {}
	local function Plain(value)
		if Mock.IsSecret(value) then return value.secretValue end
		return value
	end
	local start, length = Plain(duration.start) or 0, Plain(duration.length) or 0
	local elapsed = math.max(0, math.min(length, Mock.time - start))
	if timer.direction == Enum.StatusBarTimerDirection.RemainingTime then return 0, length, length - elapsed end
	return 0, length, elapsed
end

function Methods:SetMinMaxValues(min, max) self.__state.min, self.__state.max = min, max end
function Methods:GetMinMaxValues()
	local min, max = Mock.TimerValues(self)
	if min then return min, max end
	return self.__state.min, self.__state.max
end
function Methods:SetValue(value, interpolation)
	self.__state.value = value
	self.__state.interpolation = interpolation
	self.__state.timer = nil
end
function Methods:GetValue()
	local _, _, value = Mock.TimerValues(self)
	if value then return value end
	return self.__state.value
end
function Methods:SetStatusBarColor(r, g, b, a) self.__state.color = { r, g, b, a } end
function Methods:SetOrientation(orientation) self.__state.orientation = orientation end
function Methods:GetOrientation() return self.__state.orientation or "HORIZONTAL" end
function Methods:SetReverseFill(reverse) self.__state.reverseFill = reverse end
function Methods:GetReverseFill() return self.__state.reverseFill == true end
function Methods:SetRotatesTexture(rotates) self.__state.rotatesTexture = rotates end
function Methods:GetRotatesTexture() return self.__state.rotatesTexture == true end
-- Takes Enum.StatusBarFillStyle or the older names ("CENTER").
function Methods:SetFillStyle(style) self.__state.fillStyle = style end
function Methods:GetFillStyle() return self.__state.fillStyle or Enum.StatusBarFillStyle.Standard end
function Methods:SetTimerDuration(duration, interpolation, direction)
	self.__state.timer = { duration = duration, interpolation = interpolation, direction = direction }
end
function Methods:GetTimerDuration()
	return self.__state.timer and self.__state.timer.duration
end

function Methods:SetTimeFromStart(start, length)
	self.__state.start, self.__state.length = start, length
end
function Methods:SetTimeFromEnd(finish, length)
	self.__state.start, self.__state.length = finish - length, length
end
function Methods:SetTimeSpan(start, finish)
	self.__state.start, self.__state.length = start, finish - start
end
function Methods:IsZero()
	local length = self.__state.length
	if Mock.IsSecret(length) then length = length.secretValue end
	return (length or 0) == 0
end

-- Texture
-- Wrap modes ("CLAMP", "REPEAT", "CLAMPTOBLACKADDITIVE") decide what a mask
-- shows outside its own rect.
function Methods:SetTexture(texture, wrapH, wrapV)
	self.__state.texture = texture
	self.__state.wrapH, self.__state.wrapV = wrapH, wrapV
end
function Methods:SetTexCoord(...) self.__state.texCoords = { ... } end
function Methods:SetBlendMode(mode) self.__state.blendMode = mode end
function Methods:GetBlendMode() return self.__state.blendMode or "BLEND" end
function Methods:SetTextureSliceMargins(left, top, right, bottom)
	self.__state.sliceMargins = { left, top, right, bottom }
end
function Methods:GetTextureSliceMargins()
	local margins = self.__state.sliceMargins
	if margins then return unpack(margins) end
end
function Methods:SetTextureSliceMode(mode) self.__state.sliceMode = mode end
function Methods:GetTextureSliceMode() return self.__state.sliceMode end
-- Like SetVertexColor, it sets the vertex colours: each replaces the other.
function Methods:SetGradient(orientation, minColor, maxColor)
	self.__state.gradient = { orientation, { minColor:GetRGBA() }, { maxColor:GetRGBA() } }
	self.__state.vertexColor = nil
end
function Methods:SetDesaturated(desaturated)
	Record(self, "SetDesaturated", desaturated)
	self.__state.desaturated = desaturated
end
function Methods:SetDesaturation(strength)
	assert(type(strength) == "number", "bad argument #1 to 'SetDesaturation' (Usage: self:SetDesaturation(strength))")
	Record(self, "SetDesaturation", strength)
	self.__state.desaturation = strength
end
function Methods:GetTexture() return self.__state.texture end
-- The file data ID of what the texture shows: its file, or its atlas's file.
function Methods:GetTextureFileID()
	local texture = self.__state.texture
	if type(texture) == "number" then return texture end
	local atlas = type(texture) == "string" and texture:match("^atlas:(.*)$")
	if atlas then
		local info = C_Texture.GetAtlasInfo(atlas)
		return info and tonumber(info.file)
	end
	return ClientData.FileID(texture)
end
-- A texture's masks, in the order they were added; each adds once.
function Methods:AddMaskTexture(mask)
	local masks = self.__state.masks or {}
	self.__state.masks = masks
	for _, added in ipairs(masks) do
		if added == mask then return end
	end
	masks[#masks + 1] = mask
end
function Methods:RemoveMaskTexture(mask)
	local masks = self.__state.masks or {}
	for index = #masks, 1, -1 do
		if masks[index] == mask then table.remove(masks, index) end
	end
end
function Methods:GetNumMaskTextures() return #(self.__state.masks or {}) end
function Methods:GetMaskTexture(index) return (self.__state.masks or {})[index] end
-- The Minimap's mask file: it shapes the map the client draws, not the
-- Minimap's child frames. The client has no getter.
function Methods:SetMaskTexture(file) self.__state.maskTexture = file end
-- Observed in game (Forever 1.60.1.71542, FramesUI_Gallery lab): a texture
-- keeps one alpha. The vertex colour's alpha and SetAlpha write the same
-- value and the last call wins; a colour without an alpha keeps it.
function Methods:SetVertexColor(r, g, b, a)
	if a == nil and self.__type == "Texture" then a = self.__state.alpha end
	self.__state.vertexColor = { r, g, b, a }
	self.__state.gradient = nil
	if a ~= nil and self.__type == "Texture" then self.__state.alpha = a end
end
function Methods:GetVertexColor()
	local color = self.__state.vertexColor or {}
	return color[1] or 1, color[2] or 1, color[3] or 1, color[4] or 1
end
function Methods:SetColorTexture(r, g, b, a) self.__state.colorTexture = { r, g, b, a } end
-- Like the client, the texture then reports the atlas's file and drops
-- earlier texture coordinates: the atlas brings its own sub-rectangle.
-- With useAtlasSize it takes the atlas's size, and it tiles where the atlas
-- does. An atlas C_Texture.GetAtlasInfo doesn't know changes neither.
function Methods:SetAtlas(atlas, useAtlasSize)
	Record(self, "SetAtlas", atlas, useAtlasSize)
	self.__state.atlas = atlas
	self.__state.texture = "atlas:" .. tostring(atlas)
	self.__state.texCoords = nil
	local info = type(atlas) == "string" and C_Texture.GetAtlasInfo(atlas)
	if not info then return end
	self.__state.horizTile, self.__state.vertTile = info.tilesHorizontally, info.tilesVertically
	if useAtlasSize then Methods.SetSize(self, info.width, info.height) end
end
-- The atlas SetAtlas set, until SetTexture sets a file instead.
function Methods:GetAtlas()
	local s = self.__state
	if s.atlas and s.texture == "atlas:" .. tostring(s.atlas) then return s.atlas end
end
-- A tiling texture repeats at its own size: one texel per unit of the region.
function Methods:SetHorizTile(tile) self.__state.horizTile = tile == true end
function Methods:GetHorizTile() return self.__state.horizTile == true end
function Methods:SetVertTile(tile) self.__state.vertTile = tile == true end
function Methods:GetVertTile() return self.__state.vertTile == true end

-- FontString
-- A region's or font object's own font, else the one of the font object it
-- inherits (SetFontObject, XML inherits), followed up the chain.
local function InheritedFont(region)
	local seen = {}
	while type(region) == "table" and rawget(region, "__state") and not seen[region] do
		seen[region] = true
		local font = region.__state.font
		if font and font[1] then return font end
		region = region.__state.fontObject
		if type(region) == "string" then region = rawget(_G, region) end
	end
end
function Methods:GetFont()
	return unpack(InheritedFont(self) or {})
end

function Methods:SetFont(path, size, flags)
	Record(self, "SetFont", path, size, flags)
	if type(path) ~= "string" or path == "" then
		return false
	end
	self.__state.font = { path, size, flags }
	return true
end
-- Like the client: a FontString needs a font before it can show text.
local function RequireFont(fs)
	local s = fs.__state
	if fs.__type == "FontString" and not (s.font or s.fontObject) then
		error("FontString:SetText(): Font not set", 3)
	end
end
-- A button's text is its font string's (SetFontString), as in the client;
-- the button keeps a copy.
local function ButtonFontString(self)
	if self.__type ~= "FontString" then return self.__state.fontString end
end
function Methods:SetText(text)
	RequireFont(self)
	self.__state.text = text
	local fs = ButtonFontString(self)
	if fs then fs.__state.text = text end
end
-- A button's text size is its font string's (0 without one).
function Methods:GetTextWidth()
	local fs = ButtonFontString(self)
	return fs and Methods.GetStringWidth(fs) or 0
end
function Methods:GetTextHeight()
	local fs = ButtonFontString(self)
	return fs and Methods.GetStringHeight(fs) or 0
end
function Methods:SetFontObject(font) self.__state.fontObject = font end
function Methods:SetFormattedText(fmt, ...)
	RequireFont(self)
	if AnySecret(...) then
		self.__state.text = Mock.Secret(fmt)
	else
		self.__state.text = string.format(fmt, ...)
	end
	local fs = ButtonFontString(self)
	if fs then fs.__state.text = self.__state.text end
end
function Methods:GetText()
	local fs = ButtonFontString(self)
	if fs then return fs.__state.text end
	-- An empty edit box answers "" (MoneyInputFrame_GetCopper compares with it).
	if self.__type == "EditBox" then return self.__state.text or "" end
	return self.__state.text
end
function Methods:SetTextColor(r, g, b, a) self.__state.textColor = { r, g, b, a } end
-- Text metrics come from wowproof.text, the measurer the proof draws with:
-- the real font file (Fonts\\ paths through the game font source), at
-- Mock.textScale device pixels per UI unit times the effective scale. Without
-- LuaJIT or a font file it falls back to visible characters times the size
-- times 0.62 and warns once per font. Secret text keeps the old fixed 50.
Mock.textScale = 1
-- function(path) -> local .ttf file; nil uses the game font source.
Mock.fontFile = nil

local textMeasurer
local function TextMeasurer()
	if textMeasurer == nil then
		local ok, Text = pcall(require, "wowproof.text")
		local GameFonts = ok and require("wowproof.sources.game_fonts")
		local AddonFiles = ok and require("wowproof.sources.addon_files")
		local gameFonts = ok and GameFonts.Default()
		local function Fonts(path)
			return AddonFiles.Resolve(path) or (gameFonts and gameFonts(path))
		end
		textMeasurer = ok and { Text = Text, fonts = Fonts } or false
	end
	return textMeasurer or nil
end

local function Font(region)
	return InheritedFont(region) or {}
end
local function FontSize(region)
	return Font(region)[2] or 12
end

local warnedFonts = {}
local function TextLayout(region)
	local s = region.__state
	local font = Font(region)
	local measurer = TextMeasurer()
	local resolve = Mock.fontFile or (measurer and measurer.fonts)
	local file = measurer and font[1] and resolve and resolve(font[1])
	if not file then
		local key = tostring(font[1])
		if not warnedFonts[key] then
			warnedFonts[key] = true
			io.stderr:write("wowmock: no font file for " .. key .. ", text widths are estimated\n")
		end
		return nil
	end
	return measurer.Text.Layout({
		text = s.text,
		file = file,
		height = font[2] or 12,
		scale = Mock.textScale * region:GetEffectiveScale(),
		width = s.width,
		maxHeight = s.height,
		wordWrap = s.wordWrap,
		nonSpaceWrap = s.nonSpaceWrap,
		maxLines = s.maxLines,
		spacing = s.spacing,
	})
end

local function EstimatedWidth(region, text)
	local plain = text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", "WW"):gsub("|A.-|a", "WW")
	return #plain * FontSize(region) * 0.62
end

-- The layout of the font string's text, or nil and the reason: "empty",
-- "secret", or "estimate" (no measurer).
local function Measured(region)
	local text = region.__state.text
	if text == nil or text == "" then return nil, "empty" end
	if type(text) ~= "string" and type(text) ~= "number" then return nil, "secret" end
	local layout = TextLayout(region)
	if layout then return layout end
	return nil, "estimate"
end

local function TextWidth(region, field)
	local layout, reason = Measured(region)
	if layout then return layout[field] end
	if reason == "secret" then return 50 end
	if reason == "estimate" then return EstimatedWidth(region, tostring(region.__state.text)) end
	return 0
end

function Methods:GetStringWidth() return TextWidth(self, "width") end
function Methods:GetUnboundedStringWidth() return TextWidth(self, "unbounded") end
function Methods:GetWrappedWidth() return TextWidth(self, "width") end
function Methods:GetStringHeight()
	local layout, reason = Measured(self)
	if layout then return layout.height end
	if reason == "empty" then return 0 end
	return FontSize(self)
end
-- Sets the text and sizes the font string to it.
function Methods:SetTextToFit(text)
	Methods.SetText(self, text)
	Methods.SetSize(self, Methods.GetUnboundedStringWidth(self), Methods.GetStringHeight(self))
end
function Methods:GetNumLines()
	local layout, reason = Measured(self)
	if layout then return layout.numLines end
	return reason == "empty" and 0 or 1
end
function Methods:IsTruncated()
	local layout = Measured(self)
	return layout ~= nil and layout.truncated
end
function Methods:GetLineHeight() return FontSize(self) end
function Methods:SetWordWrap(wrap) self.__state.wordWrap = wrap end
function Methods:CanWordWrap() return self.__state.wordWrap ~= false end
function Methods:SetNonSpaceWrap(wrap) self.__state.nonSpaceWrap = wrap end
function Methods:CanNonSpaceWrap() return self.__state.nonSpaceWrap == true end
function Methods:SetMaxLines(lines) self.__state.maxLines = lines end
function Methods:GetMaxLines() return self.__state.maxLines or 0 end
function Methods:SetSpacing(spacing) self.__state.spacing = spacing end
function Methods:GetSpacing() return self.__state.spacing or 0 end
-- A font string without its own shadow reads its font object's; fonts and
-- font strings start with none (offset 0, 0 in black).
local function FontObjectState(region)
	local object = region.__state.fontObject
	if type(object) == "string" then object = rawget(_G, object) end
	return type(object) == "table" and rawget(object, "__state") or {}
end
function Methods:SetShadowOffset(x, y) self.__state.shadowOffset = { x, y } end
function Methods:GetShadowOffset()
	local offset = self.__state.shadowOffset or FontObjectState(self).shadowOffset or { 0, 0 }
	return offset[1], offset[2]
end
function Methods:SetShadowColor(r, g, b, a) self.__state.shadowColor = { r, g, b, a or 1 } end
function Methods:GetShadowColor()
	local color = self.__state.shadowColor or FontObjectState(self).shadowColor or { 0, 0, 0, 1 }
	return color[1], color[2], color[3], color[4]
end

-- Cooldown: what wowproof draws (its adapter's Cooldown). Start and duration
-- are seconds on the mock clock; a paused cooldown shows the time it paused at.
function Methods:SetDrawSwipe(drawSwipe) self.__state.drawSwipe = drawSwipe end
function Methods:SetDrawEdge(drawEdge) self.__state.drawEdge = drawEdge end
function Methods:SetDrawBling(drawBling) self.__state.drawBling = drawBling end
function Methods:SetReverse(reverse) self.__state.reverse = reverse end
function Methods:SetCooldown(start, duration, modRate)
	self.__state.cooldown = { start = start, duration = duration, modRate = modRate }
end
-- Cooldown:Clear, and the message frames' Clear, recorded as before.
function Methods:Clear()
	Record(self, "Clear")
	self.__state.cooldown = nil
end
function Methods:Resume()
	local s = self.__state
	local cooldown = s.cooldown
	if s.pausedAt and cooldown and type(cooldown.start) == "number" then
		cooldown.start = cooldown.start + Mock.time - s.pausedAt
	end
	s.paused, s.pausedAt = false, nil
end
function Methods:SetPaused(paused)
	if paused then Methods.Pause(self) else Methods.Resume(self) end
end
function Methods:SetSwipeColor(r, g, b, a) self.__state.swipeColor = { r, g, b, a } end
function Methods:SetSwipeTexture(texture, r, g, b, a)
	self.__state.swipeTexture = texture
	if r then self.__state.swipeColor = { r, g, b, a } end
end
function Methods:SetEdgeTexture(texture, r, g, b, a)
	self.__state.edgeTexture = texture
	if r then self.__state.edgeColor = { r, g, b, a } end
end
function Methods:SetEdgeColor(r, g, b, a) self.__state.edgeColor = { r, g, b, a } end
function Methods:SetEdgeScale(scale) self.__state.edgeScale = scale end
-- A duration object's span; a zero one clears the cooldown when `clearIfZero`.
function Methods:SetCooldownFromDurationObject(duration, clearIfZero)
	if Methods.IsZero(duration) then
		if clearIfZero then self.__state.cooldown = nil end
		return
	end
	local span = duration.__state
	self.__state.cooldown = { start = span.start, duration = span.length, modRate = 1 }
end
function Methods:SetHideCountdownNumbers(hide) self.__state.hideCountdownNumbers = hide end
function Methods:SetCountdownFont(font) self.__state.countdownFont = font end

-- Slider
-- ScrollFrame: the client lays the scroll child out at the frame's top left,
-- moved up by the vertical scroll and left by the horizontal one.
local function PlaceScrollChild(frame)
	local child = frame.__state.scrollChild
	if not child then return end
	child.__state.points = { { "TOPLEFT", frame, "TOPLEFT",
		-(frame.__state.horizontalScroll or 0), frame.__state.verticalScroll or 0 } }
end
function Methods:SetScrollChild(child)
	self.__state.scrollChild = child
	Methods.SetParent(child, self)
	PlaceScrollChild(self)
end
function Methods:GetScrollChild() return self.__state.scrollChild end
function Methods:SetVerticalScroll(offset)
	self.__state.verticalScroll = offset
	PlaceScrollChild(self)
end
function Methods:GetVerticalScroll() return self.__state.verticalScroll or 0 end
function Methods:SetHorizontalScroll(offset)
	self.__state.horizontalScroll = offset
	PlaceScrollChild(self)
end
function Methods:GetHorizontalScroll() return self.__state.horizontalScroll or 0 end

function Methods:GetThumbTexture()
	if not self.__state.thumb then
		self.__state.thumb = NewObject("Texture", self)
		self.__state.thumb.__state.layer = "ARTWORK"
	end
	return self.__state.thumb
end
-- A texture object becomes the thumb; a file or atlas path fills the
-- slider's own thumb texture. The thumb sits at the value along the slider.
function Methods:SetThumbTexture(asset)
	if type(asset) == "table" then
		self.__state.thumb = asset
		return
	end
	Methods.GetThumbTexture(self):SetTexture(asset)
end

-- EditBox: the text draws inside the insets (left, right, top, bottom).
function Methods:SetTextInsets(left, right, top, bottom) self.__state.textInsets = { left, right, top, bottom } end
function Methods:GetTextInsets()
	local insets = self.__state.textInsets or { 0, 0, 0, 0 }
	return insets[1], insets[2], insets[3], insets[4]
end
function Methods:SetMultiLine(multiLine) self.__state.multiLine = multiLine == true end
function Methods:IsMultiLine() return self.__state.multiLine == true end

-- DropdownButton (Blizzard menu system): GenerateMenu runs the generator
function Methods:GetScrollPercentage() return self.__state.scrollPercentage or 0 end
function Methods:SetScrollPercentage(value) self.__state.scrollPercentage = math.max(0, math.min(1, value)) end
-- ScrollBox (CallbackRegistryMixin): offsets are set directly, without a view extent.
function Methods:GetDerivedScrollOffset() return self.__state.scrollOffset or 0 end
function Methods:ScrollToOffset(offset)
	self.__state.scrollOffset = offset
	for _, callback in ipairs((self.__state.callbacks or {}).OnScroll or {}) do callback() end
end
function Methods:SetDataProvider(provider)
	self.__state.dataProvider, self.__state.scrollOffset = provider, 0
end
function Methods:RegisterCallback(event, func)
	self.__state.callbacks = self.__state.callbacks or {}
	self.__state.callbacks[event] = self.__state.callbacks[event] or {}
	table.insert(self.__state.callbacks[event], func)
end

-- against a fake root description so menu code gets exercised.
function Methods:SetupMenu(generator)
	self.__state.menuGenerator = generator
	self:GenerateMenu()
end
function Methods:GenerateMenu()
	local generator = self.__state.menuGenerator
	if generator then
		local root = NewObject("MenuDescription")
		generator(self, root)
		self.__state.menu = root
	end
end
local function AddMenuElement(menu, kind, text, fields)
	local element = NewObject("MenuElement")
	element.__state.kind, element.__state.text = kind, text
	for key, value in pairs(fields) do element.__state[key] = value end
	menu.__state.elements = menu.__state.elements or {}
	table.insert(menu.__state.elements, element)
	return element
end
function Methods:CreateRadio(text, isSelected, setSelected, data)
	local element = AddMenuElement(self, "radio", text, { isSelected = isSelected, setSelected = setSelected, data = data })
	isSelected()
	return element
end
function Methods:CreateCheckbox(text, isSelected, setSelected, data)
	local element = AddMenuElement(self, "checkbox", text, { isSelected = isSelected, setSelected = setSelected, data = data })
	isSelected()
	return element
end
function Methods:CreateButton(text, callback, data)
	return AddMenuElement(self, "button", text, { callback = callback, data = data })
end
function Methods:CreateTitle(text)
	return AddMenuElement(self, "title", text, {})
end
function Methods:AddInitializer(initializer)
	self.__state.initializers = self.__state.initializers or {}
	table.insert(self.__state.initializers, initializer)
end

-- Events
function Methods:RegisterEvent(event) self.__state.events[event] = true; Mock.registeredEvents[event] = true end
function Methods:RegisterUnitEvent(event) self.__state.events[event] = true; Mock.registeredEvents[event] = true end
function Methods:UnregisterEvent(event) self.__state.events[event] = nil end
function Methods:UnregisterAllEvents() self.__state.events = {} end
function Methods:IsEventRegistered(event) return self.__state.events[event] == true end
-- GameTooltip's owner and lines (wowmock/tooltip.lua).
require("wowmock.tooltip")(Mock)
local Input = require("wowmock.input")(Mock)
-- Blizzard's menus and static popups, picked and answered (wowmock/dialogs.lua).
require("wowmock.dialogs")(Mock)

function Mock.FireEvent(event, ...)
	-- IsLoggedIn turns true as PLAYER_LOGIN fires.
	if event == "PLAYER_LOGIN" then Mock.loggedIn = true end
	-- Native aura containers follow their unit's auras before the addons hear of them.
	if event == "UNIT_AURA" then
		for _, obj in ipairs(registry) do
			local s = obj.__state
			if s.assignAuras and s.unit and s.unit:lower() == tostring(...):lower() then s.assignAuras(obj) end
		end
	end
	for _, obj in ipairs(registry) do
		if obj.__state.events[event] and obj.__state.scripts.OnEvent then
			Dispatch(obj.__state.scripts.OnEvent, obj, event, ...)
		end
	end
end

-- Blizzard_SharedXML ScrollingEditBoxTemplate (ScrollingEditBoxMixin): a
-- multi-line EditBox in a ScrollBox. Only the mixin methods we use.
function Mock.DecorateScrollingEditBox(frame)
	local scrollBox = NewObject("Frame", frame)
	scrollBox.__state.template = "WowScrollBox"
	local editBox = NewObject("EditBox", scrollBox)
	editBox.__state.multiLine, editBox.__state.fontObject, editBox.__state.text = true, "GameFontHighlight", ""
	frame.ScrollBox, scrollBox.EditBox = scrollBox, editBox
	function frame:GetScrollBox() return scrollBox end
	function frame:GetEditBox() return editBox end
	function frame:SetText(text) editBox:SetText(text) end
	function frame:GetText() return editBox:GetText() end
	function frame:GetInputText() return editBox:GetText() end
	function frame:ClearText() editBox:SetText("") end
	function frame:SetFocus() editBox:SetFocus() end
	function frame:ClearFocus() editBox:ClearFocus() end
end

-- AuraContainer (Blizzard_CustomAuraContainer): groups create a batch of
-- buttons up front through their initializeFrame, like the real frame batch does.
-- Once the host loaded the real button template, SetUnit, UpdateAllAuras and
-- UNIT_AURA assign the unit's auras (Mock.State) to each group's buttons.
function Mock.DecorateAuraContainer(container)
	local s = container.__state
	s.groups, s.groupOrder = {}, {}
	local function AddFrames(self, group, count)
		local options = group.options
		for _ = 1, count do
			-- Blizzard's own button once the host loaded its template (README,
			-- Aura buttons); the methods below stand in for the engine either way.
			local button
			if Mock.intrinsics.AuraButton and Mock.templates.CustomAuraButtonTemplate then
				button = CreateFrame("AuraButton", nil, self, "CustomAuraButtonTemplate")
			else
				button = NewObject("Button", self)
				button.__state.template = "CustomAuraButtonTemplate"
			end
			button.__state.auraRestricted = true
			button.__state.dispelTextures = {}
			button.__state.auraAssignedAnimations = {}
			function button:AddAuraAssignedAnimation(animation)
				assert(animation:IsObjectType("AnimationGroup"), "expected an AnimationGroup")
				local ancestor = animation:GetParent()
				while ancestor and ancestor ~= self do ancestor = ancestor:GetParent() end
				assert(ancestor == self, "animation must descend from its aura button")
				assert(not self.__state.auraAssignedAnimations[animation], "animation already registered")
				self.__state.auraAssignedAnimations[animation] = true
			end
			function button:RemoveAuraAssignedAnimation(animation)
				self.__state.auraAssignedAnimations[animation] = nil
			end
			function button:SetCancelAuraButtons(tokens)
				assert(tokens == nil or type(tokens) == "string", "cancelAuraButtons must be a string or nil")
				local clicks = {}
				for token in (tokens or ""):gmatch("[^,%s]+") do clicks[#clicks + 1] = token end
				assert(tokens == nil or #clicks > 0, "cancelAuraButtons must contain at least one click token")
				self.__state.cancelAuraButtons = tokens
				self:RegisterForClicks(unpack(clicks))
			end
			function button:MockUpdateDispelTextures(dispelName)
				if dispelName then self.__state.dispelName = dispelName end
				for texture, opts in pairs(self.__state.dispelTextures) do
					local name = self.__state.dispelName or "Magic"
					local color = opts.customDispelColorMap and opts.customDispelColorMap[name]
						or AuraUtil.GetAuraBorderColor(name)
					if opts.customDispelColorCurve then
						local ids = { None = 0, Magic = 1, Curse = 2, Disease = 3, Poison = 4,
							Stealth = 5, Invisibility = 6, All = 7, Enrage = 9, Bleed = 11 }
						color = opts.customDispelColorCurve:Evaluate(ids[name] or 12)
					end
					texture:SetVertexColor(color:GetRGBA())
					-- Auras without a dispel type light only opted-in textures.
					texture:SetShown(name ~= "None" or opts.showWithoutDispelType == true)
				end
			end
			function button:AddDispelTypeTexture(texture, opts)
				assert(not self.__state.dispelTextures[texture], "duplicate dispel texture")
				self.__state.dispelTextures[texture] = opts
				self:MockUpdateDispelTextures()
			end
			function button:RemoveDispelTypeTexture(texture)
				assert(self.__state.dispelTextures[texture], "unregistered dispel texture")
				self.__state.dispelTextures[texture] = nil
			end
			-- The engine fills bound texts right away (here, during AddAuraGroup).
			function button:SetApplicationCount(fs) fs:SetText("") end
			function button:SetDurationText(fs, options)
				self.__state.durationText = { fontString = fs, options = options }
				fs:SetText("")
			end
			group.frames[#group.frames + 1] = button
			-- The addon's callback keeps its taint inside the engine's update.
			Mock.RunTainted(options.initializeFrame, button)
		end
	end
	local function NewGroup(self, key, filter, options, count)
		local group = { filter = filter, options = options, frames = {}, enabled = true }
		s.groups[key] = group
		table.insert(s.groupOrder, key)
		AddFrames(self, group, count)
		return group
	end
	-- Gives each enabled group's buttons the unit's matching auras in order,
	-- up to the group's maximum, and clears the rest. Blizzard builds another
	-- batch of buttons when a group runs out.
	local function AssignGroup(self, group)
		local max = group.max or group.options.maxFrameCount or math.huge
		local auras = {}
		if s.unit and group.enabled then
			-- The engine gives Blizzard's button code plain aura data: the mock's
			-- secrets refuse comparisons even in untainted code.
			local secret = Mock.aurasSecret
			Mock.aurasSecret = false
			auras = C_UnitAuras.GetUnitAuras(s.unit, group.filter, max ~= math.huge and max or nil)
			Mock.aurasSecret = secret
		end
		while #group.frames < #auras do AddFrames(self, group, 10) end
		for index, button in ipairs(group.frames) do
			local aura = auras[index]
			if not aura then
				button:ClearAuraInstance()
			else
				aura.auraType = AuraContainerAuraDataType.Aura
				local _, current = button:GetAuraInstance()
				if current and current.auraInstanceID == aura.auraInstanceID then
					button:UpdateAuraInstance(s.unit, aura)
				else
					button:SetAuraInstance(s.unit, aura)
				end
			end
		end
	end
	-- The engine's flow layout (CustomAuraContainerFlowLayoutMixin) places the
	-- enabled groups' shown buttons by layoutIndex, then by registration, and
	-- sizes the container to them. Slots take no part: their hosts anchor them.
	local flow = AnchorUtil.CreateFlowLayout()
	function flow:GetElementSize(_, element, group)
		local width, height = element:GetSize()
		return group.elementWidth or width, group.elementHeight or height
	end
	function flow:ApplyElementLayout(owner, element, anchorPoint, offsetX, offsetY)
		element:ClearAllPoints()
		element:SetPoint(anchorPoint, owner, anchorPoint, offsetX, offsetY)
	end
	function flow:OnLayoutComplete(owner, width, height) owner:SetSize(width, height) end
	local function ApplyLayout(self)
		local described = {}
		for index, key in ipairs(s.groupOrder) do
			local group = s.groups[key]
			if group.enabled and not group.slot then
				local options = group.layout or group.options.layout or {}
				local elements = {}
				for _, button in ipairs(group.frames) do
					if button:HasAuraInstance() then elements[#elements + 1] = button end
				end
				described[#described + 1] = { order = options.layoutIndex or index, index = index, group = {
					elements = elements, elementSpacing = options.elementSpacing or 0,
					lineSpacing = options.lineSpacing or 0, groupSpacing = options.groupSpacing or 0,
					groupLineSpacing = options.groupLineSpacing, forceNewLine = options.forceNewLine,
					elementWidth = options.elementWidth, elementHeight = options.elementHeight,
				} }
			end
		end
		table.sort(described, function(a, b)
			if a.order ~= b.order then return a.order < b.order end
			return a.index < b.index
		end)
		local groups = {}
		for index, description in ipairs(described) do groups[index] = description.group end
		flow:Apply(self, groups)
	end
	local function AssignAll(self)
		local real = false
		for _, key in ipairs(s.groupOrder) do
			local group = s.groups[key]
			-- The stand-in buttons have no aura display to fill.
			if group.frames[1] and group.frames[1].SetAuraInstance then
				AssignGroup(self, group)
				real = true
			end
		end
		if real then ApplyLayout(self) end
	end
	-- The engine assigns auras as Blizzard code, so it may touch buttons that
	-- deny tainted access, whichever addon call or event set it off.
	local function AssignAuras(self) Mock.RunUntainted(AssignAll, self) end
	s.assignAuras = AssignAuras
	-- Blizzard asserts AuraUtil.IsValidFilterString on every filter string.
	local function AssertFilter(filter)
		local known = API.Snapshot().lua.auraFilters
		for component in filter:gmatch("[^| ]+") do
			assert(known[component:gsub("^!", "")], "Unknown aura filter component: '" .. component .. "'")
		end
	end
	function container:AddAuraGroup(key, filter, options)
		AssertFilter(filter)
		-- Blizzard builds a batch up front (CustomAuraContainerConstants
		-- .FrameCreationBatchSize), whatever the group's maximum.
		NewGroup(self, key, filter, options, 10)
		AssignAuras(self)
		-- Groups resize the container: Blizzard forbids untrusted layout
		-- scripts on it and on everything depending on its geometry.
		s.layoutAspect = true
	end
	function container:SetAuraGroupEnabled(key, enabled) s.groups[key].enabled = enabled; AssignAuras(self) end
	function container:SetAuraGroupFilterString(key, filter)
		AssertFilter(filter)
		s.groups[key].filter = filter
		AssignAuras(self)
	end
	function container:SetAuraGroupMaxFrameCount(key, max) s.groups[key].max = max; AssignAuras(self) end
	function container:SetAuraGroupLayout(key, layout) s.groups[key].layout = layout; AssignAuras(self) end
	function container:SetAuraGroupCandidateFilters(key, filters) s.groups[key].candidateFilters = filters end
	function container:SetAuraGroupSortMethod(key, method, direction) s.groups[key].sort = { method, direction } end
	function container:AddAuraSlot(key, filter, options)
		assert(not InCombatLockdown(), "Native aura slots must be prepared outside combat")
		AssertFilter(filter)
		-- A native slot initializes exactly one button, unlike a flowing group.
		local group = NewGroup(self, key, filter, options, 1)
		group.max, group.slot = 1, true
		s.slots = s.slots or {}
		s.slots[key] = group
		AssignAuras(self)
		return group.frames[1]
	end
	function container:SetAuraSlotFilterString(key, filter)
		AssertFilter(filter)
		s.slots[key].filter = filter
		AssignAuras(self)
	end
	function container:SetAuraSlotEnabled(key, enabled) s.slots[key].enabled = enabled; AssignAuras(self) end
	function container:SetAuraSlotCandidateFilters(key, filters) s.slots[key].candidateFilters = filters end
	function container:GetAuraGroupFrameCount(key) return #s.groups[key].frames end
	function container:GetAuraGroupFrame(key, index) return s.groups[key].frames[index] end
	function container:SetUnit(unit)
		assert(type(unit) == "string", "AuraContainer:SetUnit requires a string")
		s.unit = unit
		s.updates = (s.updates or 0) + 1
		AssignAuras(self)
	end
	function container:GetUnit() return s.unit end
	function container:UpdateAllAuras()
		s.updates = (s.updates or 0) + 1
		AssignAuras(self)
	end
	function container:SetEnabled(enabled)
		s.enabled = enabled
		if not enabled then
			for _, group in pairs(s.groups) do
				for _, button in ipairs(group.frames) do
					for animation in pairs(button.__state.auraAssignedAnimations) do animation:Stop() end
				end
			end
		end
	end
	function container:IsEnabled() return s.enabled == true end
	function container:SetFlowLayoutAnchorPoint(point)
		s.flowAnchor = point
		flow:SetAnchorPoint(point)
		AssignAuras(self)
	end
	function container:SetFlowLayoutAxis(axis)
		s.flowAxis = axis
		flow:SetLayoutAxis(axis)
		AssignAuras(self)
	end
	function container:SetFlowLayoutGrowthDirection(x, y)
		s.growth = { x, y }
		flow:SetGrowthDirection(x, y)
		AssignAuras(self)
	end
	function container:SetFlowLayoutMaximumLineSize(size)
		s.lineSize = size
		flow:SetMaximumLineSize(size or math.huge)
		AssignAuras(self)
	end
end

-- Other API ---------------------------------------------------------------------

-- A colour from Blizzard_SharedXMLBase's CreateColor (its ColorMixin), which
-- Mock.Install loads.
local function NewColor(r, g, b, a)
	return CreateColor(r, g, b, a or 1)
end

-- Global aliases of the Lua libraries: Blizzard_SharedXMLBase/Compat.lua's
-- and the engine's own (API.ENGINE_LUA).
local LUA_ALIASES = {
	abs = math.abs, ceil = math.ceil, floor = math.floor, max = math.max, min = math.min, mod = math.fmod,
	sqrt = math.sqrt, random = math.random,
	gmatch = string.gmatch, gsub = string.gsub, strbyte = string.byte,
	strchar = string.char, strfind = string.find, strlen = string.len, strlower = string.lower,
	strmatch = string.match, strrep = string.rep, strrev = string.reverse, strsub = string.sub,
	strupper = string.upper,
	sort = table.sort, tinsert = table.insert, tremove = table.remove,
}

-- strsplit(delimiters, text[, pieces]): every character of `delimiters`
-- splits; at most `pieces` results, the last keeping the rest of the text.
local function StrSplit(delimiters, text, pieces)
	local separator = "[" .. delimiters:gsub("[%]%^%-%%]", "%%%0") .. "]"
	local parts, start = {}, 1
	while not pieces or #parts < pieces - 1 do
		local first, last = text:find(separator, start)
		if not first then break end
		parts[#parts + 1] = text:sub(start, first - 1)
		start = last + 1
	end
	parts[#parts + 1] = text:sub(start)
	return unpack(parts, 1, #parts)
end

-- hooksecurefunc([owner,] name, hook): `hook` runs after the original with
-- the same arguments; callers still get the original's results. Like the
-- client, the hook runs with the taint of the code that set it: an addon's
-- hook stays tainted when secure code calls the function.
local function HookSecureFunc(owner, name, hook)
	if type(owner) == "string" then owner, name, hook = _G, owner, name end
	local original = owner[name]
	assert(type(original) == "function", "hooksecurefunc: " .. tostring(name) .. " is not a function")
	local tainted = untainted == 0
	local function Pack(...) return { n = select("#", ...), ... } end
	owner[name] = function(...)
		local results = Pack(original(...))
		if tainted then Mock.RunTainted(hook, ...) else hook(...) end
		return unpack(results, 1, results.n)
	end
end

local function NewCurve(isColor)
	local curve = { points = {}, isColor = isColor, curveType = 0 }
	function curve:SetType(curveType) self.curveType = curveType end
	function curve:GetType() return self.curveType end
	function curve:AddPoint(x, y)
		self.points[#self.points + 1] = { x, y }
		table.sort(self.points, function(a, b) return a[1] < b[1] end)
	end
	function curve:Evaluate(x)
		if Mock.IsSecret(x) then
			if self.isColor then
				return NewColor(Mock.Secret("r"), Mock.Secret("g"), Mock.Secret("b"), Mock.Secret("a"))
			end
			return Mock.Secret("curve")
		end
		local points = self.points
		if x <= points[1][1] then
			return points[1][2]
		end
		for i = 2, #points do
			local p0, p1 = points[i - 1], points[i]
			if x <= p1[1] then
				if self.curveType == Enum.LuaCurveType.Step then
					return x == p1[1] and p1[2] or p0[2]
				end
				local t = (x - p0[1]) / (p1[1] - p0[1])
				local a, b = p0[2], p1[2]
				if type(a) == "table" then
					return NewColor(a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t, a.a + (b.a - a.a) * t)
				end
				return a + (b - a) * t
			end
		end
		return points[#points][2]
	end
	return curve
end

-- The client's string.format accepts secrets (result is a secret string).
local format = string.format
string.format = function(fmt, ...)
	for i = 1, select("#", ...) do
		if Mock.IsSecret((select(i, ...))) then
			return Mock.Secret(fmt)
		end
	end
	return format(fmt, ...)
end

-- The client's presized table constructor (LuaTableExtensions).
local hasTableNew, newTable = pcall(require, "table.new")
if not hasTableNew then newTable = function() return {} end end
table.create = function(arraySizeHint, nodeSizeHint)
	return newTable(arraySizeHint, nodeSizeHint or 0)
end

--[[
C_EncodingUtil stand-in. Round trips are faithful; the byte formats are not:
"CBOR" is a private tagged encoding, "compression" a marker prefix, base64 is
real (RFC 4648). Like the client, decoders return nothing for input they
can't read, and DeserializeCBOR raises on malformed data.
]]
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64_INDEX = {}
for i = 1, 64 do B64_INDEX[B64:sub(i, i)] = i - 1 end

local function EncodeBase64(source)
	local out = {}
	for i = 1, #source, 3 do
		local a, b, c = source:byte(i, i + 2)
		local n = a * 65536 + (b or 0) * 256 + (c or 0)
		local chars = {}
		for j = 1, 4 do
			local index = math.floor(n / 64 ^ (4 - j)) % 64
			chars[j] = B64:sub(index + 1, index + 1)
		end
		if not b then chars[3] = "=" end
		if not c then chars[4] = "=" end
		out[#out + 1] = table.concat(chars)
	end
	return table.concat(out)
end

local function DecodeBase64(source)
	if #source % 4 ~= 0 or source:find("[^%w%+/=]") or source:find("=[^=]") then return nil end
	local out = {}
	for i = 1, #source, 4 do
		local n, pad = 0, 0
		for j = i, i + 3 do
			local char = source:sub(j, j)
			if char == "=" then pad = pad + 1 end
			n = n * 64 + (B64_INDEX[char] or 0)
		end
		local bytes = string.char(math.floor(n / 65536) % 256, math.floor(n / 256) % 256, n % 256)
		out[#out + 1] = bytes:sub(1, 3 - pad)
	end
	return table.concat(out)
end

local function Serialize(value, out, ignoreErrors)
	local kind = type(value)
	if kind == "nil" then out[#out + 1] = "z"
	elseif kind == "boolean" then out[#out + 1] = value and "T" or "F"
	elseif kind == "number" then out[#out + 1] = "n" .. string.format("%.17g", value) .. ";"
	elseif kind == "string" then out[#out + 1] = "s" .. #value .. ":" .. value
	elseif kind == "table" then
		out[#out + 1] = "{"
		for k, v in pairs(value) do
			Serialize(k, out, ignoreErrors)
			Serialize(v, out, ignoreErrors)
		end
		out[#out + 1] = "}"
	elseif ignoreErrors then out[#out + 1] = "z"
	else error("SerializeCBOR: unsupported value type " .. kind, 3) end
end

local function Deserialize(source, pos)
	local tag = source:sub(pos, pos)
	if tag == "z" then return nil, pos + 1
	elseif tag == "T" then return true, pos + 1
	elseif tag == "F" then return false, pos + 1
	elseif tag == "n" then
		local text, after = source:match("^([^;]+);()", pos + 1)
		local number = text and tonumber(text)
		if not number then error("DeserializeCBOR: malformed number", 0) end
		return number, after
	elseif tag == "s" then
		local length, start = source:match("^(%d+):()", pos + 1)
		if not length or start + length - 1 > #source then error("DeserializeCBOR: malformed string", 0) end
		return source:sub(start, start + length - 1), start + length
	elseif tag == "{" then
		local result = {}
		pos = pos + 1
		while source:sub(pos, pos) ~= "}" do
			if pos > #source then error("DeserializeCBOR: unterminated map", 0) end
			local key, value
			key, pos = Deserialize(source, pos)
			value, pos = Deserialize(source, pos)
			if key == nil then error("DeserializeCBOR: nil map key", 0) end
			result[key] = value
		end
		return result, pos + 1
	end
	error("DeserializeCBOR: malformed data", 0)
end

local COMPRESSED = "\31mockdeflate\31"

function Mock.NewEncodingUtil()
	return {
		SerializeCBOR = function(value, options)
			local out = {}
			Serialize(value, out, options and options.ignoreSerializationErrors)
			return table.concat(out)
		end,
		DeserializeCBOR = function(source)
			local value, pos = Deserialize(source, 1)
			if pos <= #source then error("DeserializeCBOR: trailing data", 0) end
			return value
		end,
		CompressString = function(source) return COMPRESSED .. source end,
		DecompressString = function(source)
			if source:sub(1, #COMPRESSED) ~= COMPRESSED then return end
			return source:sub(#COMPRESSED + 1)
		end,
		EncodeBase64 = function(source) return EncodeBase64(source) end,
		DecodeBase64 = function(source)
			local decoded = DecodeBase64(source)
			if decoded then return decoded end
		end,
	}
end

local extensions = {}

-- Registers (or replaces, by name) a host's extra mock pieces.
function Mock.Extend(name, extension)
	assert(type(name) == "string" and type(extension) == "table", "Mock.Extend(name, extension)")
	extension.name = name
	for index, existing in ipairs(extensions) do
		if existing.name == name then
			extensions[index] = extension
			return
		end
	end
	extensions[#extensions + 1] = extension
end

function Mock.ClearExtensions()
	extensions = {}
end

local function RunExtensions(step)
	for _, extension in ipairs(extensions) do
		if extension[step] then extension[step](Mock) end
	end
end

-- Runs the pending C_Timer.After callbacks, in the order they were scheduled.
function Mock.RunTimers()
	local timers = Mock.timers
	Mock.timers = {}
	for _, timer in ipairs(timers) do Dispatch(timer.callback) end
end

local function RunDueTimers()
	for _, key in ipairs({ "blizzardTimers", "timers" }) do
		local due, waiting = {}, {}
		for _, timer in ipairs(Mock[key]) do
			local list = timer.due <= Mock.time and due or waiting
			list[#list + 1] = timer
		end
		Mock[key] = waiting
		for _, timer in ipairs(due) do
			-- A timer untainted code started runs untainted.
			if timer.secure then Mock.RunUntainted(Dispatch, timer.callback) else Dispatch(timer.callback) end
		end
	end
end

local function ShownChain(obj)
	while type(obj) == "table" and rawget(obj, "__state") do
		local shown = obj.__state.shown
		if Mock.IsSecret(shown) then shown = shown.secretValue end
		if not shown then return false end
		obj = obj.__state.parent
	end
	return true
end

-- Spec functions that run at the end of each Mock.Advance step. Mock.Install
-- clears them.
local stepHooks = {}

-- Runs fn(elapsed, Mock.frame) at the end of every Mock.Advance step, after
-- the OnUpdate scripts and animations, to check invariants on each frame.
-- Its errors always raise. Returns a function that removes it.
function Mock.OnStep(fn)
	assert(type(fn) == "function", "Mock.OnStep(fn)")
	stepHooks[#stepHooks + 1] = fn
	return function()
		for index, hook in ipairs(stepHooks) do
			if hook == fn then table.remove(stepHooks, index) return end
		end
	end
end

-- Moves the clock `seconds` forward in steps of about `step` seconds (default
-- 0.1), like the client's frame loop: each step counts a frame (Mock.frame),
-- moves the player (State.SetSpeed), runs the C_Timer.After callbacks that
-- came due, the OnUpdate scripts of visible frames, the animation groups
-- playing on visible regions, then the Mock.OnStep hooks.
--[[
The client's layout pass, once a frame step: every shown frame with an
OnSizeChanged script whose anchors set its size gets it when that size
changed since the last pass (or from its stored size, the first time), and
so does one whose size an OnLoad set. Anchoring alone, as in an XML load,
fires nothing until then.
]]
function Mock.LayoutPass()
	for _, obj in ipairs(registry) do
		local s = obj.__state
		local onSizeChanged = s.scripts and s.scripts.OnSizeChanged
		if onSizeChanged and not Mock.IsAnimationObject(obj) and ShownChain(obj) and not Mock.HasLayoutAspect(obj) then
			local byWidth, byHeight = AnchoredAxes(obj)
			local width, height = Methods.GetSize(obj)
			local last = s.laidOut or { s.width, s.height }
			local moved = (byWidth or byHeight) and not Mock.IsSecret(width) and not Mock.IsSecret(height)
				and (width ~= last[1] or height ~= last[2])
			if moved or s.sizePending then
				s.laidOut, s.sizePending = { width, height }, nil
				Dispatch(onSizeChanged, obj, width, height)
			end
		end
	end
end

function Mock.Advance(seconds, step)
	assert(type(seconds) == "number" and seconds >= 0, "Mock.Advance(seconds[, step])")
	local steps = math.ceil(seconds / (step or 0.1) - 1e-9)
	local start, elapsed = Mock.time, steps > 0 and seconds / steps or 0
	for index = 1, steps do
		Mock.time = start + seconds * index / steps
		Mock.tickTime = elapsed
		Mock.frame = Mock.frame + 1
		World.Step(elapsed)
		MinimapEngine.Step()
		RunDueTimers()
		for _, obj in ipairs(registry) do
			local onUpdate = obj.__state.scripts and obj.__state.scripts.OnUpdate
			if onUpdate and not Mock.IsAnimationObject(obj) and ShownChain(obj) then Dispatch(onUpdate, obj, elapsed) end
		end
		Mock.StepAnimations(elapsed)
		Relayout()
		Mock.LayoutPass()
		for _, hook in ipairs({ unpack(stepHooks) }) do hook(elapsed, Mock.frame) end
	end
end

Mock.templates = {}
-- Templates XML defined, by name: { build = its Mock.templates builder, inherits = its inherits list }.
Mock.xmlTemplates = {}

-- Builds the inherited templates of a comma-separated `template` list that
-- Mock.templates knows into `frame`, in order; true when there was one.
function Mock.ApplyTemplates(frame, template)
	local applied = false
	for part in (template or ""):gmatch("[^,%s]+") do
		local build = Mock.templates[part]
		if build then
			build(frame)
			applied = true
		end
	end
	return applied
end

-- Virtual Texture, FontString and Line templates by name (XML, or a host's
-- Lua builders): function(region) building the template's content into `region`.
Mock.regionTemplates = {}

-- Builds the templates of a comma-separated `template` list that
-- Mock.regionTemplates knows into `region`, in order. For a FontString, a
-- name that is no template is its font object, as in the client.
function Mock.ApplyRegionTemplates(region, template)
	for part in (template or ""):gmatch("[^,%s]+") do
		local build = Mock.regionTemplates[part]
		if build then
			build(region)
		elseif region.__type == "FontString" then
			region.__state.fontObject = part
		end
	end
end

-- Frame types XML declares with intrinsic="true", by name:
-- { type = the object type its frames get, build = function(frame) }.
Mock.intrinsics = {}

-- CreateFrame without running OnLoad: also returns whether an intrinsic or a
-- template from Mock.templates was built in (CreateFrame then runs OnLoad,
-- like the client). An intrinsic's content comes before the templates'.
-- The intrinsic `frameType` names, in any case, as the client takes it
-- (Blizzard_WorldMap creates a "DROPDOWNBUTTON").
local function Intrinsic(frameType)
	if type(frameType) ~= "string" then return nil end
	if Mock.intrinsics[frameType] then return Mock.intrinsics[frameType] end
	for intrinsicName, intrinsic in pairs(Mock.intrinsics) do
		if intrinsicName:lower() == frameType:lower() then return intrinsic end
	end
end

function Mock.NewFrame(frameType, name, parent, template)
	local intrinsic = Intrinsic(frameType)
	-- Blizzard_Minimap's Minimap takes over from the one Mock.Install made.
	local standIn = name == "Minimap" and rawget(_G, "Minimap")
	if standIn then Methods.Hide(standIn) end
	local obj = NewObject(intrinsic and intrinsic.type or frameType or "Frame", parent, name)
	obj.__state.template = template
	if template and template:find("Secure", 1, true) then obj.__state.protected = true end
	if template and template:find(LAYOUT_ASPECT_TEMPLATE, 1, true) then obj.__state.layoutAspect = true end
	if parent and parent == rawget(_G, "Minimap") then rawset(obj, "__strict", true) end
	if frameType == "AuraContainer" then
		assert(not InCombatLockdown(), "Native aura containers cannot be created in combat")
		Mock.DecorateAuraContainer(obj)
	elseif template == "ScrollingEditBoxTemplate" then
		Mock.DecorateScrollingEditBox(obj)
	end
	if intrinsic then intrinsic.build(obj) end
	return obj, Mock.ApplyTemplates(obj, template) or intrinsic ~= nil
end

-- The client's bit library: LuaJIT has one, plain Lua 5.1 gets this stand-in.
local function Bitwise(keep)
	return function(a, b)
		local result, place = 0, 1
		a, b = a % 2 ^ 32, b % 2 ^ 32
		for _ = 1, 32 do
			if keep(a % 2, b % 2) then result = result + place end
			a, b, place = math.floor(a / 2), math.floor(b / 2), place * 2
		end
		return result
	end
end
Mock.BIT = {
	band = Bitwise(function(x, y) return x == 1 and y == 1 end),
	bor = Bitwise(function(x, y) return x == 1 or y == 1 end),
	bxor = Bitwise(function(x, y) return x ~= y end),
	bnot = function(a) return 2 ^ 32 - 1 - a % 2 ^ 32 end,
	lshift = function(a, n) return (a * 2 ^ n) % 2 ^ 32 end,
	rshift = function(a, n) return math.floor((a % 2 ^ 32) / 2 ^ n) end,
}

-- GlobalStrings.lua entries addons and their libraries read.
Mock.GLOBAL_STRINGS = {
	ACCEPT = "Accept", ALL = "All", BACKGROUND = "Background", CANCEL = "Cancel", CLOSE = "Close", COLOR = "Color",
	COMMAND = "Command", CUSTOM = "Custom", FACTION = "Faction", HELP_LABEL = "Help", HIDE = "Hide", HIGH = "High",
	HUD_EDIT_MODE_MENU = "Edit Mode", IGNORE = "Ignore", LABEL_NOTE = "Note", LOW = "Low", MUTE = "Mute",
	MUTED = "Muted", NO = "No", NONE = "None", OKAY = "Okay", PVP = "PvP", RESET_POSITION = "Reset Position",
	SHORT = "Short", SHOW = "Show", UKNOWNBEING = "Unknown Being", USE = "Use", YES = "Yes",
}

-- The game messages the mock fires (UI_INFO_MESSAGE), by stand-in index.
Mock.GAME_MESSAGES = { "ERR_TRADE_COMPLETE" }

-- C_CreatureInfo.GetClassInfo by classID, with the client's class colour as
-- RRGGBB (C_ClassColor's DB values behind RAID_CLASS_COLORS).
local CLASSES = {
	[1] = { "Warrior", "WARRIOR", "c69b6d" }, [2] = { "Paladin", "PALADIN", "f48cba" },
	[3] = { "Hunter", "HUNTER", "aad372" }, [4] = { "Rogue", "ROGUE", "fff468" },
	[5] = { "Priest", "PRIEST", "ffffff" }, [7] = { "Shaman", "SHAMAN", "0070dd" },
	[8] = { "Mage", "MAGE", "3fc7eb" }, [9] = { "Warlock", "WARLOCK", "8788ee" },
	[11] = { "Druid", "DRUID", "ff7c0a" },
}
Mock.CLASSES = CLASSES

local function HexColor(hex)
	local function Channel(index) return tonumber(hex:sub(index, index + 1), 16) / 255 end
	return NewColor(Channel(1), Channel(3), Channel(5))
end

-- Enums the client has outside its API documentation. GameMode and GameRule are the Forever
-- client's, from Ketho/BlizzardInterfaceResources (branch forever, commit
-- bac27281b3ee, Resources/LuaEnum.lua). StoreError is in no dump: retail's
-- values as stand-ins.
local UNDOCUMENTED_ENUMS = {
	GameMode = { Standard = 1, Plunderstorm = 2, WoWHack = 3 },
	GameRule = {
		NoDebuffLimit = 1, CharNameReservationEnabled = 2, MaxCharReservationsPerRealm = 3,
		MaxAccountCharReservationsPerContentset = 4, EtaRealmLaunchTime = 5, TrivialGroupXPPercent = 7,
		CharReservationsPerRealmReopenThreshold = 8, DisablePct = 9, HardcoreRuleset = 10,
		ReplaceAbsentGmSeconds = 11, ReplaceGmRankLastOnlineSeconds = 12, GameMode = 13, CharacterlessLogin = 14,
		VanillaNpcKnockback = 16, Runecarving = 17, TalentRespecCostMin = 18, TalentRespecCostMax = 19,
		TalentRespecCostStep = 20, VanillaRageGenerationModifier = 21, SelfFoundAllowed = 22, DisableHonorDecay = 23,
		MaxLootDropLevel = 25, MicrobarScale = 26, MaxUnitNameDistance = 27, MaxNameplateDistance = 28,
		UserAddonsDisabled = 29, UserScriptsDisabled = 30, NonPlayerNameplateScale = 31, ForcedPartyFrameScale = 32,
		CustomActionbarOverlayHeightOffset = 33, ForcedChatLanguage = 34, LandingPageFactionID = 35,
		CollectionsPanelDisabled = 36, CharacterPanelDisabled = 37, ProfessionsPanelDisabled = 38,
		TalentsPanelDisabled = 39, AchievementsPanelDisabled = 40, CommunitiesPanelDisabled = 41,
		EncounterJournalDisabled = 42, FinderPanelDisabled = 43, StoreDisabled = 44, HelpPanelDisabled = 45,
		GuildsDisabled = 46, QuestLogMicrobuttonDisabled = 47, MapPlunderstormCircle = 48,
		AfterDeathSpectatingUI = 49, FrontEndChat = 50, UniversalNameplateOcclusion = 51, FastAreaTriggerTick = 52,
		AllPlayersAreFastMovers = 53, IgnoreChrclassDisabledFlag = 54, CharacterCreateUseFixedBackgroundModel = 55,
		ForceAlteredFormsOn = 56, PlayerNameplateDifficultyIcon = 57, PlayerNameplateAlternateHealthColor = 58,
		AlwaysAllowAlliedRaces = 59, ActionbarIconIntroDisabled = 60, ReleaseSpiritGhostDisabled = 61,
		DeleteItemConfirmationDisabled = 62, ChatLinkLevelToastsDisabled = 63, BagsUIDisabled = 64,
		PetBattlesDisabled = 65, PerksProgramActivityTrackingDisabled = 66, MaximizeWorldMapDisabled = 67,
		WorldMapTrackingOptionsDisabled = 68, WorldMapTrackingPinDisabled = 69, WorldMapHelpPlateDisabled = 70,
		QuestLogPanelDisabled = 71, QuestLogSuperTrackingDisabled = 72, TutorialFrameDisabled = 73,
		IngameMailNotificationDisabled = 74, IngameCalendarDisabled = 75, IngameTrackingDisabled = 76,
		IngameWhoListDisabled = 77, RaceAlteredFormsDisabled = 78, IngameFriendsListDisabled = 79,
		MacrosDisabled = 80, CompactRaidFrameManagerDisabled = 81, EditModeDisabled = 82,
		InstanceDifficultyBannerDisabled = 83, FullCharacterCreateDisabled = 84, TargetFrameBuffsDisabled = 85,
		UnitFramePvPContextualDisabled = 86, ActionCombatTargetLockEnabled = 87, BlockWhileSheathedAllowed = 88,
		AeLootDisabled = 89, BinarySpellPushbackResist = 90, VanillaAccountMailInstant = 91,
		ClearMailOnRealmTransfer = 92, PremadeGroupFinderStyle = 93, PlunderstormAreaSelection = 94,
		GroupFinderCapabilities = 98, WorldMapLegendDisabled = 99, WorldMapFrameStrata = 100,
		MerchantFilterDisabled = 101, HousingDashboardDisabled = 102, AutoAttacksDisabled = 103,
		ObjectiveTrackerDisabled = 104, PlayerCastBarDisabled = 105, TargetCastBarDisabled = 106,
		NameplateCastBarDisabled = 107, SummoningStones = 108, TransmogEnabled = 109, SingleTargetComboPoints = 112,
		DisableRealmSelection = 113, DisableCampsites = 114, UseSimpleCharacterSelectList = 115, HideFaction = 116,
		DisableVas = 119, PersonalResourceDisplayDisabled = 129, TargetFrameDisabled = 130,
		PlayerFrameDisabled = 131, MailGameRule = 132, ForcedMultiActionBarSetting = 133,
		HideAllMultiActionBars = 135, TimerunningAllowed = 137, MaxCharactersPerContentSet = 139,
		MinUndeleteLevelRequired = 140, DoesNotCountTowardAccountCharacterMax = 142, WorldMapDisabled = 145,
		MinimapDisabled = 146, RepairArmorDisabled = 147, EjSuggestedContentDisabled = 148, EjDungeonsDisabled = 149,
		EjRaidsDisabled = 150, EjItemSetsDisabled = 151, GdapiCharacterProfileDisabled = 153, HousingEnabled = 154,
		RestrictedAchievementCategoryID = 155, EjJourneysDisabled = 156, LootMethodStyle = 157,
		ExperienceBarDisabled = 159, HideUnavailableTransmogSlots = 160, HideTransmogZeroCost = 161,
		DisableQuickJoin = 162, DisableRaidGroups = 163, UseGameTableVariation = 164,
		ActionButtonTypeOverlayStrategy = 165, RecommendLeastPopulatedRealm = 169, BagSpaceOverride = 172,
		UnflaggedPlayersCanAttackPvPFlaggedPlayers = 173, CreatureDamageMultiplierAllowedSources = 174,
		EnableAmmoSystem = 177, DisallowAbandoningLastPet = 180, ThrownWeaponsUseDurability = 181,
		AutoLearnPetSpells = 182, PvPInitialRatingOverride = 190, RPEDisabled = 195, QuestLootRoundRobin = 197,
		StandardQuestXPDecayLevelOffset = 199, MinimumXPDecayCoefficient = 200,
		ReagentBagsFitItemsOfTheirBagFamily = 206, FishingClassicDifficulty = 209, CraftFromBankRestricted = 211,
		PvPRuleset = 213, RPRuleset = 214, DynamicDistrictAffinityAssignmentAlgorithm = 216,
		TrackAchievementsDisabled = 228, EnableDifficultyMessages = 237, DontAllowPartialTicks = 241,
		EnableMaxBuffLevelDifference = 242, PreventXPAndLootForExcessiveOutsideHelp = 243,
		ManaRegenBonusStatMeansMp5 = 244, CannotSkinCreaturesTooHighLevelForYourSkinningSkill = 247,
		RangedAttackDelay = 249, AllowEmptyLoot = 251, WeaponSwapIgnoresCombatSwapCd = 252,
		PreventUnlootableItemsFromDropping = 253, RequirePvPFlagForPvPKillCredit = 255, },
	StoreError = { InvalidPaymentMethod = 0, PaymentFailed = 1, WrongCurrency = 2, BattlepayDisabled = 3,
		InsufficientBalance = 4, Other = 5, AlreadyOwned = 6, ParentalControlsNoPurchase = 7, PurchaseDenied = 8,
		ConsumableTokenOwned = 9, TooManyTokens = 10, ItemUnavailable = 11, ClientRestricted = 12 },
}

-- Constants tables only the glue screens' docs have. The store front IDs are
-- stand-ins, not the client's: GameRulesUtil only needs them distinct.
local UNDOCUMENTED_CONSTANTS = {
	AccountStoreConsts = { PlunderstormStoreFrontID = 1, WowhackStoreFrontID = 2 },
	-- Camelot's NameUtil joins a name and its surname with the first. Stand-ins:
	-- the docs give neither value; "-" is the realm separator of "Name-Realm".
	CharacterNameSeparatorConsts = { CHARACTERNAME_SURNAME_SEPARATOR = " ", CHARACTERNAME_REALMNAME_SEPARATOR = "-" },
}

local function Copy(values)
	local copy = {}
	for key, value in pairs(values) do copy[key] = value end
	return copy
end

-- Every client enum and its Enum.<Name>Meta (MinValue, MaxValue, NumValues),
-- and the Constants tables, from the API snapshot.
local function InstallEnums()
	local snapshot = API.Snapshot()
	_G.Enum, _G.Constants = {}, {}
	for name, values in pairs(snapshot.enums) do
		Enum[name] = Copy(values)
		if snapshot.enumMeta and snapshot.enumMeta[name] then Enum[name .. "Meta"] = Copy(snapshot.enumMeta[name]) end
	end
	for name, values in pairs(UNDOCUMENTED_ENUMS) do Enum[name] = Enum[name] or Copy(values) end
	for name, values in pairs(snapshot.constants or {}) do Constants[name] = Copy(values) end
	for name, values in pairs(UNDOCUMENTED_CONSTANTS) do Constants[name] = Constants[name] or Copy(values) end
end

-- Client globals nearly every addon (and Titan Panel) reads: the logged-in
-- player, money and zone, screen size, chat, popups, the classic dropdown
-- menu and the menu manager. Mock.player* fields drive the player answers.
local function InstallClientGlobals()
	local noop = function() end
	_G.bit = rawget(_G, "bit") or Mock.BIT
	for name, text in pairs(Mock.GLOBAL_STRINGS) do _G[name] = text end
	_G.date, _G.time = os.date, os.time
	_G.issecurevariable = function() return false end

	Mock.loggedIn = false
	_G.IsLoggedIn = function() return Mock.loggedIn end
	Mock.playerGuid = "Player-1-00000001"
	Mock.guids = { player = Mock.playerGuid }
	_G.GetPlayerInfoByGUID = function(guid)
		if guid ~= Mock.playerGuid then return nil end
		local className, classFile = UnitClass("player")
		local race, raceFile = UnitRace("player")
		return className, classFile, race, raceFile, 2, (UnitName("player")), GetRealmName()
	end
	_G.C_CreatureInfo = {
		GetClassInfo = function(classID)
			local class = CLASSES[classID]
			if class then return { className = class[1], classFile = class[2], classID = classID } end
		end,
	}
	-- Blizzard_FrameXMLBase/Constants.lua. Blizzard_SharedXML/ClassColors.lua
	-- builds RAID_CLASS_COLORS from C_ClassColor.
	_G.LOCALIZED_CLASS_NAMES_MALE, _G.LOCALIZED_CLASS_NAMES_FEMALE = {}, {}
	-- More of it, read by Blizzard_AuraContainer.
	_G.INVSLOT_MAINHAND, _G.INVSLOT_OFFHAND, _G.INVSLOT_RANGED = 16, 17, 18
	-- Its container constants. The API docs give NumBagSlots and
	-- NumReagentBagSlots as engine names without values: Enum.BagIndex has
	-- four bags after the backpack, then the reagent bag, then the bank tabs.
	local inventory = Constants.InventoryConstants
	inventory.NumBagSlots = inventory.NumBagSlots or Enum.BagIndex.Bag_4
	inventory.NumReagentBagSlots = inventory.NumReagentBagSlots or Enum.BagIndex.ReagentBag - Enum.BagIndex.Bag_4
	_G.BACKPACK_CONTAINER = Enum.BagIndex.Backpack
	_G.NUM_BAG_SLOTS, _G.NUM_REAGENTBAG_SLOTS = inventory.NumBagSlots, inventory.NumReagentBagSlots
	_G.NUM_TOTAL_EQUIPPED_BAG_SLOTS = NUM_BAG_SLOTS + NUM_REAGENTBAG_SLOTS
	-- Blizzard_UnitFrame/Shared/PartyFrame.lua.
	_G.MAX_PARTY_MEMBERS = 4
	-- The engine's LE_GAME_ERR_* indexes for UI_ERROR_MESSAGE and
	-- UI_INFO_MESSAGE, and GetGameMessageInfo's GlobalStrings name for each.
	-- Stand-in: no client data lists the values, so these number the
	-- messages the mock fires from 1 (Mock.GAME_MESSAGES).
	for index, name in ipairs(Mock.GAME_MESSAGES) do _G["LE_GAME_" .. name] = index end
	_G.GetGameMessageInfo = function(gameErrorIndex) return Mock.GAME_MESSAGES[gameErrorIndex] end
	_G.QUESTION_MARK_ICON = "INTERFACE\\ICONS\\INV_MISC_QUESTIONMARK.BLP"
	for _, class in pairs(CLASSES) do
		LOCALIZED_CLASS_NAMES_MALE[class[2]] = class[1]
		LOCALIZED_CLASS_NAMES_FEMALE[class[2]] = class[1]
	end
	_G.C_ClassColor = {
		GetClassColor = function(token)
			assert(type(token) == "string" or Mock.IsSecret(token), "C_ClassColor.GetClassColor requires a class token")
			-- Native engine oracle: addon Lua must never unwrap a secret token.
			local key = Mock.IsSecret(token) and token.secretValue or token
			for _, class in pairs(CLASSES) do
				if class[2] == key then return HexColor(class[3]) end
			end
		end,
	}
	Mock.level, Mock.money = 60, 0
	-- Mock.xp / Mock.xpMax, Mock.resting and Mock.inPetBattle drive the
	-- experience and pet battle answers (Titan's XP and bar setup reads them).
	Mock.xp, Mock.xpMax, Mock.resting, Mock.inPetBattle = 1200, 5000, false, false
	_G.UnitXP = function() return Mock.xp end
	_G.UnitXPMax = function() return Mock.xpMax end
	_G.IsResting = function() return Mock.resting end
	_G.GetXPExhaustion = function() return nil end
	_G.C_PetBattles = { IsInBattle = function() return Mock.inPetBattle end }
	_G.GetMoney = function() return Mock.money end
	_G.GetBindLocation = function() return Mock.zone end
	_G.GetAverageItemLevel = function() return 0, 0, 0 end
	_G.RequestTimePlayed = noop
	_G.GetScreenWidth = function() return UIParent.__state.width > 0 and UIParent.__state.width or Mock.SCREEN.width end
	_G.GetScreenHeight = function() return UIParent.__state.height > 0 and UIParent.__state.height or Mock.SCREEN.height end
	-- The display in device pixels: Mock.SCREEN, a 1920x1080 display unless a
	-- spec changes it. PixelUtil divides the client's 768 unit screen by its height.
	_G.GetPhysicalScreenSize = function() return Mock.SCREEN.width, Mock.SCREEN.height end
	_G.debugstack = DebugStack

	_G.StaticPopupDialogs = {}
	_G.ChatFrame1 = NewObject("ScrollingMessageFrame", UIParent, "ChatFrame1")
	_G.DEFAULT_CHAT_FRAME = ChatFrame1
	-- InsertLink fills the focused macro or chat edit box, and none has focus.
	-- Blizzard_DeprecatedChatInfo aliases it as ChatEdit_InsertLink, which
	-- AceGUI's edit boxes hooksecurefunc.
	_G.ChatFrameUtil = { DisplayTimePlayed = noop, InsertLink = function() return false end }
	_G.ChatEdit_InsertLink = ChatFrameUtil.InsertLink
end

-- Drops the previous install's named widgets from _G. Each one reaches the
-- previous UIParent through its parents, so a single leftover name keeps that
-- whole client (widgets, timers, closures) alive into the next install.
local function ForgetNamedObjects()
	for _, obj in ipairs(registry or {}) do
		local name = rawget(obj, "__state") and obj.__state.name
		if type(name) == "string" and rawget(_G, name) == obj then _G[name] = nil end
	end
end

function Mock.Install()
	ForgetNamedObjects()
	-- Client chat belongs to the mock, not the test runner's stdout, with
	-- raw arguments: print and then Blizzard_PrintHandler's print handler.
	Mock.messages = {}
	local function Chat(...) Mock.messages[#Mock.messages + 1] = { ... } end
	_G.print = Chat
	registry = {}
	Relayout()
	Mock.objects = registry
	Mock.time = 100
	Mock.frame = 0
	stepHooks = {}
	callCounts, msPerCall, countedMs = nil, nil, 0
	Mock.collectErrors, Mock.errors, Mock.errorHandler = false, {}, nil
	Mock.animating = {}
	Mock.raidTargets = {}
	Mock.dead, Mock.ghosts = {}, {}
	Mock.attackable, Mock.difficulties = {}, {}
	Mock.incomingResurrections = {}
	Mock.pvpInfo = {}
	Mock.ranges = {}
	Mock.spellRanges = {}
	Mock.registeredEvents = {}
	-- C_Timer callbacks wait until a spec runs them (Mock.RunTimers) or the
	-- clock reaches them (Mock.Advance). A ticker schedules its next tick when
	-- one runs. Timers Blizzard's own code starts while Mock.Install loads it
	-- (SmoothStatusBar's ticker) stay in Mock.blizzardTimers, which only
	-- Mock.Advance runs, so Mock.timers holds the addon's alone.
	Mock.timers, Mock.blizzardTimers = {}, {}
	local function TimerList() return Mock.loadingBlizzard and "blizzardTimers" or "timers" end
	local function Schedule(seconds, callback, key)
		local list = Mock[key or TimerList()]
		list[#list + 1] = { seconds = seconds, due = Mock.time + seconds, callback = callback, secure = issecure() }
	end
	local function NewTicker(seconds, callback, iterations)
		local list = TimerList()
		local handle, ticks = { cancelled = false }, 0
		function handle:Cancel() self.cancelled = true end
		function handle:IsCancelled() return self.cancelled end
		local function Tick()
			if handle.cancelled then return end
			ticks = ticks + 1
			if not iterations or ticks < iterations then Schedule(seconds, Tick, list) else handle.cancelled = true end
			callback(handle)
		end
		Schedule(seconds, Tick, list)
		return handle
	end
	_G.C_Timer = {
		After = function(seconds, callback)
			assert(type(seconds) == "number" and type(callback) == "function", "C_Timer.After(seconds, callback)")
			Schedule(seconds, callback)
		end,
		NewTicker = NewTicker,
		NewTimer = function(seconds, callback) return NewTicker(seconds, callback, 1) end,
		-- Signals call `callback(key)` once the clock reaches their time. The
		-- client owns these timers, so they wait in Mock.blizzardTimers.
		NewTimedSignalMap = function(callback)
			local map, times = NewObject("TimedSignalMap"), {}
			function map:SignalAt(key, time)
				times[key] = time
				Schedule(math.max(0, time - Mock.time), function()
					if times[key] ~= time then return end
					times[key] = nil
					callback(key)
				end, "blizzardTimers")
			end
			function map:SignalAfter(key, seconds) self:SignalAt(key, Mock.time + seconds) end
			function map:CancelSignal(key) times[key] = nil end
			function map:CancelAllSignals() times = {} end
			function map:HasSignal(key) return times[key] ~= nil end
			function map:GetSignalTime(key) return times[key] end
			return map
		end,
	}
	_G.UnitAttackSpeed = function() return Secret(2.6), Secret(1.8), Secret(2.8) end
	Mock.aurasSecret = false
	-- A spec's own role for every unit; the default reads the state.
	Mock.assignedRole = State.ROLE_FROM_STATE

	_G.LibStub = nil
	-- Frame templates by name (XML virtual frames, or a host's Lua builders):
	-- function(frame) building the template's content into `frame`.
	Mock.templates = {}
	Mock.xmlTemplates = {}
	Mock.animationTemplates = {}
	-- Virtual region templates and intrinsic frame types (wowmock/xml.lua).
	Mock.regionTemplates = {}
	Mock.intrinsics = {}
	for _, extension in ipairs(extensions) do
		for _, name in ipairs(extension.globals or {}) do _G[name] = nil end
	end
	-- Nothing reaches the previous client any more: free it now, so the
	-- collector's next threshold follows the new client, not the old one.
	-- LuaJIT's compiled traces keep the widgets and closures they were
	-- specialised on, so they go first.
	if rawget(_G, "jit") then jit.flush() end
	collectgarbage("collect")

	_G.Secret = Mock.Secret
	_G.issecretvalue = Mock.IsSecret
	-- Secure code may read every value; addon code no secret one.
	_G.canaccessallvalues = function(...)
		if untainted > 0 then return true end
		for i = 1, select("#", ...) do
			if Mock.IsSecret((select(i, ...))) then return false end
		end
		return true
	end

	_G.CreateFrame = function(frameType, name, parent, template)
		local obj, templated = Mock.NewFrame(frameType, name, parent, template)
		if templated then Methods.RunScript(obj, "OnLoad") end
		return obj
	end
	_G.CreateFont = function(name)
		return NewObject("Font", nil, name)
	end
	-- Blizzard_Fonts_Shared/Shared/Fonts.xml: the default GameFont set (roman).
	-- The GameFont families have a 1, -1 black shadow; the tooltip ones none.
	for _, font in ipairs({
		{ "GameFontNormal", 12, 1, 0.82, 0 }, { "GameFontNormalSmall", 10, 1, 0.82, 0 },
		{ "GameFontNormalLarge", 16, 1, 0.82, 0 }, { "GameFontHighlight", 12, 1, 1, 1 },
		{ "GameFontHighlightSmall", 10, 1, 1, 1 }, { "GameFontHighlightLarge", 16, 1, 1, 1 },
		{ "GameFontDisable", 12, 0.5, 0.5, 0.5 }, { "GameFontDisableSmall", 10, 0.5, 0.5, 0.5 },
		{ "GameTooltipText", 12, 1, 1, 1 }, { "GameTooltipTextSmall", 10, 1, 1, 1 },
		{ "GameTooltipHeaderText", 14, 1, 1, 1 },
	}) do
		local object = CreateFont(font[1])
		object:SetFont([[Fonts\FRIZQT__.TTF]], font[2], "")
		object:SetTextColor(font[3], font[4], font[5])
		if font[1]:find("^GameFont") then
			object:SetShadowOffset(1, -1)
			object:SetShadowColor(0, 0, 0, 1)
		end
	end
	-- The client's GlobalStrings, and its GlobalColor table: Blizzard_SharedXMLBase/Color.lua
	-- makes every DB colour <baseTag> and <baseTag>_CODE.
	for name, text in pairs(ClientData.Strings()) do _G[name] = text end
	_G.C_UIColor = { GetColors = ClientData.Colors }
	_G.WorldFrame = NewObject("Frame", nil, "WorldFrame")
	_G.UIParent = NewObject("Frame", nil, "UIParent")
	-- Like the client, UIParent (and WorldFrame) fill the screen.
	UIParent.__state.width, UIParent.__state.height = Mock.SCREEN.width, Mock.SCREEN.height
	WorldFrame.__state.width, WorldFrame.__state.height = Mock.SCREEN.width, Mock.SCREEN.height
	_G.Minimap = NewObject("Minimap", UIParent, "Minimap")
	Minimap:SetSize(140, 140)
	_G.UISpecialFrames = {}
	_G.SlashCmdList = {}
	_G.GetTime = function() return Mock.time end
	-- The last frame's length: Mock.Advance's step, 0 before the first.
	Mock.tickTime = 0
	_G.GetTickTime = function() return Mock.tickTime end
	-- Milliseconds on the mock clock, so profiling code stays reproducible,
	-- plus the cost of the widget calls since Mock.CountedClock.
	_G.debugprofilestop = function() return Mock.time * 1000 + countedMs end
	_G.GetServerTime = function() return 1700000000 + math.floor(Mock.time) end
	-- The server clock as a CalendarTime (UTC). wowmock/world.lua adds
	-- IsDayTime from the game clock.
	local function CalendarTime()
		local date = os.date("!*t", GetServerTime())
		return { year = date.year, month = date.month, monthDay = date.day, weekday = date.wday, hour = date.hour,
			minute = date.min }
	end
	_G.C_DateAndTime = {
		GetCurrentCalendarTime = CalendarTime,
		GetServerTimeLocal = function() return GetServerTime() end,
	}
	_G.GetLocale = function() return "enUS" end
	_G.GetRealmName = function() return "TestRealm" end
	_G.GetCurrentRegion = function() return 3 end
	_G.GetCurrentRegionName = function() return "EU" end
	_G.UnitFactionGroup = function() return "Alliance", "Alliance" end
	_G.UnitEffectiveLevel = function() return 30 end
	_G.UnitQuestTrivialLevelRange = function() return 8 end
	-- Blizzard_FrameXMLBase/Constants.lua and Mainline/DifficultyUtil.lua.
	_G.QuestDifficultyColors = {
		impossible = { r = 1.00, g = 0.10, b = 0.10 },
		verydifficult = { r = 1.00, g = 0.50, b = 0.25 },
		difficult = { r = 1.00, g = 0.82, b = 0.00 },
		standard = { r = 0.25, g = 0.75, b = 0.25 },
		trivial = { r = 0.50, g = 0.50, b = 0.50 },
	}
	local DIFFICULTY_KEYS = { [0] = "trivial", "standard", "difficult", "verydifficult", "impossible" }
	_G.GetDifficultyColor = function(difficulty)
		return QuestDifficultyColors[DIFFICULTY_KEYS[difficulty] or "difficult"]
	end
	_G.GetCreatureDifficultyColor = function(level)
		local levelDiff = level - UnitEffectiveLevel("player")
		if levelDiff >= 5 then return QuestDifficultyColors.impossible end
		if levelDiff >= 3 then return QuestDifficultyColors.verydifficult end
		if levelDiff >= -4 then return QuestDifficultyColors.difficult end
		if -levelDiff <= UnitQuestTrivialLevelRange("player") then return QuestDifficultyColors.standard end
		return QuestDifficultyColors.trivial
	end
	_G.UnitInRange = function(unit)
		local range = Mock.ranges[unit] or { inRange = false, checked = false }
		return range.inRange, range.checked
	end
	_G.C_Spell = {
		IsSpellInRange = function(spell, unit)
			local ranges = Mock.spellRanges[spell]
			if ranges then return ranges[unit] end
		end,
		GetSpellInfo = function(spell)
			local id = tonumber(spell) or (spell == "Flash Heal" and 2061 or nil)
			if id then return { spellID = id, name = id == 2061 and "Flash Heal" or "Spell " .. id, iconID = 135000 + id } end
		end,
		GetOverrideSpell = function(id) return Mock.spellOverrides[id] or id end,
		-- Mock.cooldowns[spellID] = { duration = seconds, onGCD = bool } marks
		-- an active cooldown; timings are secret, isActive/isOnGCD never are.
		GetSpellCooldown = function(id)
			local cooldown = Mock.cooldowns[id]
			return { startTime = Secret(cooldown and Mock.time or 0), duration = Secret(cooldown and cooldown.duration or 0),
				isEnabled = true, isActive = cooldown ~= nil, isOnGCD = cooldown ~= nil and cooldown.onGCD, modRate = Secret(1) }
		end,
		GetSpellCooldownDuration = function(id)
			local duration = C_DurationUtil.CreateDuration()
			local cooldown = Mock.cooldowns[id]
			duration:SetTimeFromStart(Mock.time, cooldown and cooldown.duration or 0)
			return duration
		end,
		GetSpellQueueWindow = function() return Mock.spellQueueWindow end,
		-- Mock.spells[spellID] = { name = ..., description = ... }; nothing if unknown.
		GetSpellName = function(id)
			local spell = Mock.spells[id]
			if spell then return spell.name end
		end,
		GetSpellDescription = function(id)
			local spell = Mock.spells[id]
			if spell then return spell.description end
		end,
	}
	Mock.spells = {}
	-- Blizzard_UnitFrame (always loaded): a sprite sheet cell of the raid icon sheet.
	_G.SetRaidTargetIconTexture = function(texture, index)
		texture.__state.raidTargetIndex = index
		local cell = (Mock.IsSecret(index) and index.secretValue or index) - 1
		local column, row = cell % 4, math.floor(cell / 4)
		texture.__state.texCoords = { column / 4, (column + 1) / 4, row / 4, (row + 1) / 4 }
	end
	Mock.spellOverrides, Mock.unknownSpells, Mock.cooldowns, Mock.spellQueueWindow = {}, {}, {}, 400
	-- Mock.latency = { home, world } in milliseconds.
	Mock.latency = { 40, 80 }
	_G.GetNetStats = function() return 0, 0, Mock.latency[1], Mock.latency[2] end
	_G.C_SpellBook = { IsSpellKnown = function(id) return not Mock.unknownSpells[id] end }
	-- Mock.bigDefensives[spellID]: the client's buff classification; Forever ships none.
	Mock.bigDefensives = { [642] = true }
	_G.C_UnitAuras = {
		AuraIsBigDefensive = function(id) return Mock.bigDefensives[id] == true end,
		-- No aura carries duration over into a refresh: no pandemic windows.
		GetRefreshCarryOverDuration = function() return nil end,
	}
	Mock.damageMeter, Mock.damageMeterSecret = {}, false
	_G.C_DamageMeter = {
		GetCombatSessionSourceFromType = function()
			local restricted = Mock.inCombat or Mock.damageMeterSecret
			local spells = {}
			for spellID, total in pairs(Mock.damageMeter) do
				spells[#spells + 1] = { spellID = spellID, totalAmount = restricted and Secret(total) or total }
			end
			return { combatSpells = spells, maxAmount = 0, totalAmount = 0 }
		end,
	}
	-- Mock.cursorInfo holds GetCursorInfo's returns, e.g. { "spell", slot, bank, spellID }.
	-- ClearCursor and stacks on the cursor are wowmock/items.lua's.
	Mock.cursorInfo, Mock.spellBookOpened = nil, 0
	_G.GetCursorInfo = function() if Mock.cursorInfo then return unpack(Mock.cursorInfo) end end
	_G.PlayerSpellsUtil = { OpenToSpellBookTab = function()
		assert(not InCombatLockdown(), "The spellbook opener is disabled in combat")
		Mock.spellBookOpened = Mock.spellBookOpened + 1
	end }
	-- Mock.macros: { account = { { name, icon, body }, ... }, character = { ... } }.
	-- Character macros start after MAX_ACCOUNT_MACROS, as in the client.
	Mock.macros, Mock.macroFrameOpened = { account = {}, character = {} }, 0
	_G.GetNumMacros = function() return #Mock.macros.account, #Mock.macros.character end
	_G.GetMacroInfo = function(index)
		local macro = index > 120 and Mock.macros.character[index - 120] or Mock.macros.account[index]
		if macro then return macro[1], macro[2], macro[3] end
	end
	_G.ShowMacroFrame = function()
		assert(not InCombatLockdown(), "The macro window opener is disabled in combat")
		Mock.macroFrameOpened = Mock.macroFrameOpened + 1
	end
	Mock.specIndex = 1
	_G.C_SpecializationInfo = { GetSpecialization = function() return Mock.specIndex end }
	_G.IsInRaid = function() return Mock.inRaid == true end
	_G.IsInGroup = function() return Mock.inParty == true or Mock.inRaid == true end
	_G.GetNumGroupMembers = function() return Mock.groupSize or 0 end
	-- The other members of the player's party, or of the player's raid subgroup.
	_G.GetNumSubgroupMembers = function()
		local size = Mock.groupSize or 0
		if size == 0 then return 0 end
		if not Mock.inRaid then return size - 1 end
		local function Subgroup(index) return Mock.raidSubgroups[index] or math.ceil(index / 5) end
		local count = 0
		for index = 2, size do
			if Subgroup(index) == Subgroup(1) then count = count + 1 end
		end
		return count
	end
	-- Members fill subgroups in order unless Mock.raidSubgroups[index] moves
	-- them (wowmock/state.lua's GetRaidRosterInfo).
	Mock.inRaid, Mock.inParty, Mock.groupSize, Mock.raidSubgroups = false, false, 0, {}
	_G.Clique, _G.ClickCastFrames = nil, nil
	_G.RegisterAttributeDriver = function(frame, name, condition)
		assert(not InCombatLockdown(), "Attribute drivers must be configured outside combat")
		frame.__state.drivers = frame.__state.drivers or {}
		frame.__state.drivers[name] = condition
		if name == "state-visibility" then frame:SetShown(condition ~= "hide") end
	end
	_G.UnregisterAttributeDriver = function(frame, name)
		assert(not InCombatLockdown(), "Attribute drivers must be removed outside combat")
		if frame.__state.drivers then frame.__state.drivers[name] = nil end
	end
	_G.RegisterStateDriver = _G.RegisterAttributeDriver
	_G.SecureHandlerSetFrameRef = function(frame, label, reference)
		assert(not InCombatLockdown(), "Secure frame references cannot change in combat")
		assert(not Mock.HasLayoutAspect(frame) and not Mock.HasLayoutAspect(reference), "Secure frame references cannot use forbidden frames")
		frame.__state.frameRefs = frame.__state.frameRefs or {}
		frame.__state.frameRefs[label] = reference
	end
	Mock.RunRestrictedSnippet = function(header, body, frame, ...)
		local handles, frames = {}, {}
		local function Handle(object)
			if not object then return nil end
			if handles[object] then return handles[object] end
			local handle = setmetatable({}, { __index = function(_, key)
				if key == "GetFrameRef" then return function(_, label) return Handle(Methods.GetFrameRef(object, label)) end end
				if key == "RunAttribute" then
					return function(_, name, ...)
						return Mock.RunRestrictedSnippet(object, object:GetAttribute(name), object, ...)
					end
				end
				return function(_, ...)
					local args = { ... }
					for index = 1, select("#", ...) do args[index] = frames[args[index]] or args[index] end
					return object[key](object, unpack(args, 1, select("#", ...)))
				end
			end })
			handles[object], frames[handle] = handle, object
			return handle
		end
		local chunk = assert(loadstring(body))
		setfenv(chunk, setmetatable({ self = Handle(frame), control = Handle(header) }, { __index = _G }))
		return Mock.RunUntainted(chunk, ...)
	end
	_G.SecureHandlerWrapScript = function(frame, script, header, body)
		assert(not InCombatLockdown(), "Secure wrappers cannot change in combat")
		assert(not Mock.HasLayoutAspect(frame) and not Mock.HasLayoutAspect(header), "Secure wrappers cannot use forbidden frames")
		assert(header:IsProtected(), "Secure wrapper headers must be protected")
		frame.__state.secureWrappers = frame.__state.secureWrappers or {}
		frame.__state.secureWrappers[script] = { header = header, body = body }
	end
	_G.SecureHandlerExecute = function(header, body)
		assert(not InCombatLockdown(), "Secure snippets cannot execute from addon code in combat")
		return Mock.RunRestrictedSnippet(header, body, header)
	end
	_G.RegisterUnitWatch = function(frame)
		frame.__state.unitWatched = true
	end
	_G.UnregisterUnitWatch = function(frame)
		frame.__state.unitWatched = false
	end
	_G.UnitWatchRegistered = function(frame) return frame.__state.unitWatched == true end
	-- Native SecureStateDriverManager resolves visibility first, then unit
	-- watches. A live watch can therefore override a constant hide driver.
	Mock.TickUnitVisibility = function(frame)
		local drivers = frame.__state.drivers or {}
		if drivers["state-visibility"] == "hide" then frame:Hide(); frame:SetAttribute("statehidden", true) end
		if UnitWatchRegistered(frame) then
			local exists = frame.__unit and (UnitExists(frame.__unit) or UnitIsVisible(frame.__unit))
			frame:SetShown(exists and true or false)
			frame:SetAttribute("statehidden", not exists and true or nil)
		end
	end
	-- The client's string library has trim, split and join; Compat.lua's
	-- strtrim aliases string.trim. trim takes the characters to strip
	-- (default whitespace).
	string.trim = function(s, chars)
		local class = chars and "[" .. chars:gsub("[%]%^%-%%]", "%%%0") .. "]" or "%s"
		return (s:gsub("^" .. class .. "+", ""):gsub(class .. "+$", ""))
	end
	string.split = StrSplit
	string.join = function(delimiter, ...) return table.concat({ ... }, delimiter) end
	_G.strtrim = string.trim
	_G.strlenutf8 = function(s) return #s end
	_G.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
	-- The client's table library has it too, and counts any table's keys.
	table.wipe = _G.wipe
	table.count = function(t)
		local count = 0
		for _ in pairs(t) do count = count + 1 end
		return count
	end
	-- Blizzard_SharedXMLBase's tContains is this one.
	table.contains = function(t, value)
		for _, field in pairs(t) do
			if field == value then return true end
		end
		return false
	end
	-- The rest of the client's LuaTableExtensions that TableUtil.lua aliases
	-- (tIndexOf, tDeleteItem, GetKeysArray, ...).
	table.create = function() return {} end
	table.isempty = function(t) return next(t) == nil end
	table.indexof = function(t, value)
		for index, field in ipairs(t) do
			if field == value then return index end
		end
	end
	table.removevalue = function(t, value)
		local removed = 0
		for index = #t, 1, -1 do
			if t[index] == value then
				table.remove(t, index)
				removed = removed + 1
			end
		end
		return removed
	end
	-- Moves the last entry into the gap.
	table.removeunordered = function(t, index)
		local size = #t
		index = index or size
		local value = t[index]
		t[index], t[size] = t[size], nil
		return value
	end
	table.keys = function(t)
		local keys = {}
		for key in pairs(t) do keys[#keys + 1] = key end
		return keys
	end
	table.values = function(t)
		local values = {}
		for _, value in pairs(t) do values[#values + 1] = value end
		return values
	end
	-- The client's math library extensions (LuaMathExtensions); MathUtil.lua
	-- aliases them as Round, Clamp, Lerp, Saturate and Sign.
	math.round = function(value, places)
		local factor = 10 ^ (places or 0)
		return math.floor(value * factor + 0.5) / factor
	end
	math.clamp = function(value, minimum, maximum) return math.min(math.max(value, minimum), maximum) end
	math.saturate = function(value) return math.clamp(value, 0, 1) end
	math.lerp = function(startValue, endValue, amount) return startValue + (endValue - startValue) * amount end
	math.normalize = function(value, minimum, maximum)
		return maximum == minimum and 0 or (value - minimum) / (maximum - minimum)
	end
	math.remap = function(value, sourceMinimum, sourceMaximum, destinationMinimum, destinationMaximum)
		return math.lerp(destinationMinimum, destinationMaximum, math.normalize(value, sourceMinimum, sourceMaximum))
	end
	math.sign = function(value) return value > 0 and 1 or value < 0 and -1 or 0 end
	-- A half-open [minimum, maximum) interval.
	math.wrap = function(value, minimum, maximum) return minimum + (value - minimum) % (maximum - minimum) end
	math.isnan = function(value) return value ~= value end
	math.isinf = function(value) return value == math.huge or value == -math.huge end
	math.isfinite = function(value) return not math.isnan(value) and not math.isinf(value) end
	for name, fn in pairs(LUA_ALIASES) do _G[name] = fn end
	_G.getmetatable, _G.setmetatable = Mock.GetMetatable, Mock.SetMetatable
	_G.strsplit = StrSplit
	_G.strjoin = string.join
	_G.strconcat = function(...) return table.concat({ ... }) end
	_G.hooksecurefunc = HookSecureFunc
	_G.securecall = function(fn, ...)
		if type(fn) == "string" then fn = _G[fn] end
		return fn(...)
	end
	_G.securecallfunction = function(fn, ...) return fn(...) end
	_G.securecallmethod = function(object, method, ...) return object[method](object, ...) end
	_G.issecure = function() return untainted > 0 end
	-- Stand-in: the mock taints code, not values, so a value is as secure as
	-- the code asking (issecure()).
	_G.issecurevalue = function() return untainted > 0 end
	-- Tainted code cannot read a secret; tables have no secret contents here.
	_G.canaccessvalue = function(value) return untainted > 0 or not Mock.IsSecret(value) end
	_G.canaccesstable = function() return true end
	-- The values with every secret replaced by nil.
	_G.scrub = function(...)
		local values = { ... }
		for i = 1, select("#", ...) do
			if Mock.IsSecret(values[i]) then values[i] = nil end
		end
		return unpack(values, 1, select("#", ...))
	end
	-- Sounds played, in order: { soundKitID, channel }. Blizzard_SharedXML's
	-- Sound.lua makes PlaySound the same function.
	Mock.sounds = {}
	_G.C_Sound = {
		PlaySound = function(soundKitID, channel)
			Mock.sounds[#Mock.sounds + 1] = { soundKitID, channel }
			return true, #Mock.sounds
		end,
		IsPlaying = function() return false end,
	}
	_G.PlaySound = C_Sound.PlaySound
	-- Blizzard's PortraitFrameMixin (TradeFrame, panels) calls it on every install.
	_G.SetPortraitTexture = function(texture) texture.__state.texture = "portrait" end
	Input.Install()
	_G.geterrorhandler = function() return Mock.collectErrors and Mock.ReportError or error end
	_G.INTERRUPTED = "Interrupted"
	_G.UnitFrame_OnEnter = function() end
	_G.UnitFrame_OnLeave = function() end
	_G.InCombatLockdown = function() return Mock.inCombat == true end
	-- No mock object is forbidden, so any caller may use its protected functions.
	_G.C_RestrictedActions = {
		CheckAllowProtectedFunctions = function() return true end,
		-- The combat restriction holds in combat lockdown; no other restriction is active.
		IsAddOnRestrictionActive = function(restriction)
			return restriction == Enum.AddOnRestrictionType.Combat and InCombatLockdown()
		end,
	}
	Mock.inCombat = false
	_G.FAILED = "Failed"

	_G.AuraUtil = {
		GetAuraBorderColor = function(kind)
			local colors = { Magic = { 0.2, 0.6, 1 }, Curse = { 0.6, 0, 1 }, Disease = { 0.6, 0.4, 0 }, Poison = { 0, 0.6, 0 } }
			return NewColor(unpack(colors[kind] or { 0.8, 0, 0 }))
		end,
	}
	-- Blizzard_AuraContainerShared.lua publishes these global enum tables.
	_G.AuraContainerSortMethod = { Default = 0, UnitFrameDebuff = 2, ExpirationOnly = 5 }
	_G.AuraContainerSortDirection = { Normal = 0 }
	InstallEnums()
	Mock.loadedAddons, Mock.addonMemory, Mock.profilerMetrics, Mock.modules = {}, {}, {}, {}
	Mock.addonDirs, Mock.blockedCalls, Mock.raiseBlockedCalls = {}, {}, false
	Mock.profilerEnabled, Mock.memoryUpdates = false, 0
	_G.UpdateAddOnMemoryUsage = function() Mock.memoryUpdates = Mock.memoryUpdates + 1 end
	_G.GetAddOnMemoryUsage = function(name) return Mock.addonMemory[name] or 0 end
	_G.C_AddOnProfiler = {
		IsEnabled = function() return Mock.profilerEnabled end,
		GetAddOnMetric = function(name, metric)
			local values = Mock.profilerMetrics[name]
			return values and values[metric] or 0
		end,
		GetOverallMetric = function(metric)
			local values = Mock.profilerMetrics.overall
			return values and values[metric] or 0
		end,
		-- Offline stand-in figures: CPU clock and Lua heap growth (GC paused).
		MeasureCall = function(func, ...)
			local events, start, heap = {}, os.clock(), collectgarbage("count")
			local function Snapshot(results)
				results.elapsedMilliseconds = (os.clock() - start) * 1000
				results.elapsedTicks = 0
				results.allocatedBytes = math.max(0, collectgarbage("count") - heap) * 1024
				results.deallocatedBytes = 0
				return results
			end
			local outer = Mock.measuredEvents
			Mock.measuredEvents = { record = function(name) events[#events + 1] = Snapshot({ name = name }) end }
			collectgarbage("stop")
			local returns = { pcall(func, ...) }
			collectgarbage("restart")
			Mock.measuredEvents = outer
			if not returns[1] then error(returns[2], 0) end
			return Snapshot({ events = events }), unpack(returns, 2)
		end,
		AddMeasuredCallEvent = function(name)
			assert(type(name) == "string", "AddMeasuredCallEvent requires a name")
			if Mock.measuredEvents then Mock.measuredEvents.record(name) end
		end,
	}
	_G.C_AddOns = {
		GetNumAddOns = function()
			local count = 0
			for _ in pairs(Mock.loadedAddons) do count = count + 1 end
			return count
		end,
		GetAddOnInfo = function(index)
			local names = {}
			for name in pairs(Mock.loadedAddons) do names[#names + 1] = name end
			table.sort(names)
			local name = type(index) == "number" and names[index] or index
			if not name or Mock.loadedAddons[name] == nil then return nil end
			return name, name, "", true, "", "INSECURE"
		end,
		GetAddOnMetadata = function() return "test" end,
		-- Every loaded addon is enabled for every character.
		GetAddOnEnableState = function(name)
			local names = {}
			for loaded in pairs(Mock.loadedAddons) do names[#names + 1] = loaded end
			table.sort(names)
			if type(name) == "number" then name = names[name] end
			return Mock.loadedAddons[name] ~= nil and Enum.AddOnEnableState.All or Enum.AddOnEnableState.None
		end,
		LoadAddOn = function() return true end,
		IsAddOnLoaded = function(name)
			local loaded = Mock.loadedAddons[name] == true
			return loaded, loaded
		end,
	}
	_G.IsTestBuild = function() return false end
	_G.GetBuildInfo = function()
		local version, build = API.Snapshot().version:match("^(.+)%.(%d+)$")
		local major, minor, patch = version:match("^(%d+)%.(%d+)%.(%d+)$")
		return version, build, "Oct 16 2026", major * 10000 + minor * 100 + patch
	end
	_G.C_UIFileAsset = { IsKnownFile = function() return true end }
	-- From the pinned file tables (wowmock/clientdata.lua); nil for a file they lack.
	_G.GetFileIDFromPath = ClientData.FileID
	-- Atlas metadata (AtlasInfo) from the pinned atlas table; tests may
	-- override entries by atlas name. Unknown atlases return nil, like the client.
	Mock.atlasInfo = {}
	_G.C_Texture = {
		GetAtlasInfo = function(atlas)
			local name, info = atlas, Mock.atlasInfo[atlas]
			if info == nil then name, info = ClientData.Atlas(atlas) end
			if not info then return nil end
			-- An override's optional info.uv holds the four texture coordinate fields below.
			local rect = info.uv or { info.left or 0, info.right or 1, info.top or 0, info.bottom or 1 }
			return { elementName = name, file = info.file, width = info.width, height = info.height,
				rawSize = { x = info.width, y = info.height },
				leftTexCoord = rect[1], rightTexCoord = rect[2],
				topTexCoord = rect[3], bottomTexCoord = rect[4],
				tilesHorizontally = info.tilesH == true, tilesVertically = info.tilesV == true }
		end,
	}
	local defaultAuraCurve = NewCurve(false)
	_G.AuraContainerInbound = {
		GetDefaultAuraDurationFormatter = function()
			return { GetMaxIntervalCurve = function() return defaultAuraCurve end }
		end,
	}
	_G.C_DurationUtil = {
		CreateDuration = function() return NewObject("Duration") end,
		CreateDurationTextBinding = function() return NewObject("DurationTextBinding") end,
	}
	_G.C_CurveUtil = {
		CreateCurve = function() return NewCurve(false) end,
		CreateColorCurve = function() return NewCurve(true) end,
		-- Real API: picks a colour from a (possibly secret) boolean without
		-- exposing it. The mock returns secret channels for secret input.
		EvaluateColorFromBoolean = function(value, ifTrue, ifFalse)
			if Mock.IsSecret(value) then
				return NewColor(Mock.Secret(1), Mock.Secret(1), Mock.Secret(1), Mock.Secret(1))
			end
			return value and ifTrue or ifFalse
		end,
	}
	_G.C_StringUtil = {
		WrapString = function(infix, prefix, suffix)
			if AnySecret(infix, prefix, suffix) then return Mock.Secret("wrapped") end
			return infix ~= "" and ((prefix or "") .. infix .. (suffix or "")) or ""
		end,
		CreateSecondsFormatter = function()
			local formatter = NewObject("SecondsFormatter")
			function formatter:Format(seconds)
				if Mock.IsSecret(seconds) then return Mock.Secret("duration") end
				local divisor, suffix = 1, "s"
				if seconds > 129600 then divisor, suffix = 86400, "d"
				elseif seconds > 5400 then divisor, suffix = 3600, "h"
				elseif seconds > 90 then divisor, suffix = 60, "m" end
				return tostring(math.ceil(seconds / divisor)) .. suffix
			end
			return formatter
		end,
		TruncateWhenZero = function(value)
			if Mock.IsSecret(value) then
				return Mock.Secret("truncated")
			end
			-- An integer, rounded down; empty when that is zero.
			local integer = math.floor(value)
			return integer == 0 and "" or tostring(integer)
		end,
	}
	_G.C_ColorUtil = {
		WrapTextInColor = function(text, color)
			if AnySecret(text, color.r, color.g, color.b) then return Mock.Secret("colored") end
			return color:GenerateHexColorMarkup() .. text .. "|r"
		end,
		-- ARGB hex with alpha forced to ff.
		GenerateTextColorCode = function(color)
			if AnySecret(color.r, color.g, color.b) then return Mock.Secret("colorcode") end
			local function Byte(value) return math.floor(value * 255 + 0.5) end
			return string.format("ff%02x%02x%02x", Byte(color.r), Byte(color.g), Byte(color.b))
		end,
	}
	_G.C_EncodingUtil = Mock.NewEncodingUtil()
	_G.AbbreviateNumbers = function(value)
		if Mock.IsSecret(value) then
			return Mock.Secret("abbreviated")
		end
		return tostring(value)
	end
	-- Digit grouping with the default "," separator.
	_G.BreakUpLargeNumbers = function(value)
		if Mock.IsSecret(value) then
			return Mock.Secret("brokenUp")
		end
		local text = tostring(math.floor(value))
		local grouped
		repeat
			text, grouped = text:gsub("^(-?%d+)(%d%d%d)", "%1,%2")
		until grouped == 0
		return text
	end
	-- CVars as strings, like the client. Mock.cvars[name] sets one; a CVar
	-- nobody set reads nil, its default "".
	-- The client's text size setting (Blizzard_AccessibilityTemplates) is at 100%,
	-- and maps show quest POIs (questPOI, on by default).
	Mock.cvars = { userFontScale = "1", questPOI = "1" }
	local function CVarText(value)
		if type(value) == "boolean" then return value and "1" or "0" end
		return value ~= nil and tostring(value) or nil
	end
	_G.C_CVar = {
		GetCVar = function(name) return Mock.cvars[name] end,
		GetCVarBool = function(name)
			local value = Mock.cvars[name]
			if value ~= nil then return value ~= "0" and value ~= "" end
		end,
		GetCVarDefault = function() return "" end,
		SetCVar = function(name, value)
			Mock.cvars[name] = CVarText(value)
			return true
		end,
		RegisterCVar = function(name, value)
			if Mock.cvars[name] == nil then Mock.cvars[name] = CVarText(value) or "" end
		end,
		AreCVarsLoaded = function() return true end,
		-- A bitfield CVar is a number; bit `index` counts from 1.
		GetCVarBitfield = function(name, index)
			return math.floor((tonumber(Mock.cvars[name]) or 0) / 2 ^ (index - 1)) % 2 == 1
		end,
		SetCVarBitfield = function(name, index, value)
			local number = tonumber(Mock.cvars[name]) or 0
			local isSet = math.floor(number / 2 ^ (index - 1)) % 2 == 1
			if isSet ~= (value == true) then number = number + (value and 1 or -1) * 2 ^ (index - 1) end
			Mock.cvars[name] = tostring(number)
			return true
		end,
	}
	-- Forever's standard game mode: no game rule is active.
	_G.C_GameRules = {
		IsGameRuleActive = function() return false end,
		GetGameRuleAsFloat = function() return 0 end,
		GetGameRuleAsFrameStrata = function() return "UNKNOWN" end,
		GetActiveGameMode = function() return Enum.GameMode.Standard end,
		IsStandard = function() return true end,
		IsPlunderstorm = function() return false end,
		IsWoWHack = function() return false end,
		IsHardcoreActive = function() return false end,
	}
	_G.C_Glue = { IsOnGlueScreen = function() return false end }
	_G.C_EventUtils = { IsEventValid = function(event) return API.Snapshot().events[event] ~= nil end }
	-- Item quality colours without overrides (the client's defaults).
	local QUALITY_COLORS = { [0] = "9d9d9d", "ffffff", "1eff00", "0070dd", "a335ee", "ff8000", "e6cc80", "00ccff", "00ccff" }
	local function QualityColor(quality) return HexColor(QUALITY_COLORS[quality] or "ffffff") end
	_G.C_ColorOverrides = {
		GetColorForQuality = QualityColor,
		GetDefaultColorForQuality = QualityColor,
		GetColorOverrideInfo = function() return nil end,
	}
	_G.C_InputInterfaceStyle = { GetCurrentStyle = function() return Enum.InputDeviceInterfaceType.Mkb end }
	-- The client's effects come from its database; the mock has none.
	_G.C_ScriptedAnimations = { GetAllScriptedAnimationEffects = function() return {} end }
	-- Model scenes too: a scene ID finds nothing, so ModelSceneMixin draws none.
	_G.C_ModelInfo = { GetModelSceneInfoByID = function() return nil end }
	-- Frame pools (FrameFactory) ask what a template makes: wowmock/xml.lua answers from the XML it loaded.
	_G.C_XMLUtil = { GetTemplateInfo = function(name) return require("wowmock.xml").TemplateInfo(name) end }
	-- No gamepad is connected, no cinematic plays, and no font scales with
	-- the text size setting (Blizzard_AccessibilityTemplates' TextSizeManager).
	_G.C_GamePad = {
		GetDeviceMappedState = function() return nil end,
		IsEnabled = function() return false end,
		SetAllowHoverEventsWithFreeLook = function() end,
	}
	_G.InCinematic = function() return false end
	-- A player's client, not a GM's (Blizzard_WorldMap's debug pins ask).
	_G.IsGMClient = function() return false end
	-- The cursor's shape (Mock.cursorShape: the name SetCursor set, nil for the default).
	-- The world map tutorial's bit in the closedInfoFrames CVar. Stand-in: no
	-- client data gives the engine's LE_FRAME_TUTORIAL_* values.
	_G.LE_FRAME_TUTORIAL_WORLD_MAP_FRAME = 1
	-- Emotes the player performs (the world map's READ), in order: Mock.emotes.
	Mock.emotes = {}
	_G.C_ChatInfo = _G.C_ChatInfo or {}
	C_ChatInfo.PerformEmote = function(emote)
		Mock.emotes[#Mock.emotes + 1] = emote
		return true
	end
	C_ChatInfo.CancelEmote = function() Mock.emotes[#Mock.emotes + 1] = false end
	_G.SetCursor = function(name) Mock.cursorShape = name; return true end
	_G.ResetCursor = function() Mock.cursorShape = nil end
	-- No kiosk (demo station) session runs (Blizzard_FrameXML's NavigationBar asks).
	_G.Kiosk = { IsEnabled = function() return false end }
	-- Fullscreen panels (the maximized world map) hide the UI and ask for it back:
	-- recorded in Mock.uiVisible, as UIParent's Hide and Show already do the rest.
	Mock.uiVisible = true
	_G.SetUIVisibility = function(visible) Mock.uiVisible = visible == true end
	_G.GetFonts = function() return {} end
	InstallClientGlobals()
	-- Units, auras, casts and the group (wowmock/state.lua), plain.
	State.Install(Mock, State.PLAIN_SAMPLE, false)
	-- Position, zone and map data (wowmock/world.lua).
	World.Install(Mock)
	-- Bags, items, the cursor, trade and friends (wowmock/items.lua).
	Items.Install(Mock)
	-- The quest log, watches and super-tracking (wowmock/quests.lua).
	Quests.Install(Mock)
	-- Zoom, view radius, pings and tracking (wowmock/minimap.lua).
	MinimapEngine.Install(Mock)
	require("wowmock.templates")()
	-- Blizzard's own SharedXMLBase and SharedXML (wowmock/blizzard.lua).
	local Blizzard = require("wowmock.blizzard")
	Blizzard.Install()
	Mock.loadingBlizzard = true
	local loaded, err = pcall(Blizzard.LoadDefault)
	Mock.loadingBlizzard = false
	if not loaded then error(err, 0) end
	-- Blizzard_GameTooltip's GameTooltip (GameTooltipTemplate, wowmock/templates.lua).
	local tooltipTemplate = Mock.templates.SharedTooltipTemplate and "GameTooltipTemplate"
	_G.GameTooltip = CreateFrame("GameTooltip", "GameTooltip", UIParent, tooltipTemplate)
	if rawget(_G, "setprinthandler") then setprinthandler(Chat) end
	RunExtensions("install")
	Mock.EnforceAPI()
end

-- Wraps the mock's documented global functions with the client's argument
-- checks. Runs after each install; specs that replace a global afterwards
-- can call it again.
local enforced = setmetatable({}, { __mode = "k" })
function Mock.EnforceAPI()
	for name, def in pairs(API.Snapshot().functions) do
		local namespace, key = name:match("^([%w_]+)%.([%w_]+)$")
		-- A namespace the mock lacks wraps nothing (not the global of that name).
		local owner = _G
		if namespace then owner = rawget(_G, namespace) end
		key = key or name
		local impl = type(owner) == "table" and rawget(owner, key)
		if type(impl) == "function" and not enforced[impl] then
			local wrapper = function(...)
				API.CheckArgs(nil, name, def, Mock.IsSecret, untainted > 0, ...)
				return impl(...)
			end
			enforced[wrapper] = true
			owner[key] = wrapper
		end
	end
end

--[[
Extra client UI (tooltips, scroll boxes, class colours), plus a unit API that
returns secret values (as with forced combat restrictions).
]]
function Mock.InstallUI()
	local Secret = Mock.Secret
	local function CatchAll(name) return NewObject(name) end

	_G.ColorPickerFrame = CatchAll("ColorPickerFrame")
	_G.GetRaidTargetIndex = function(unit) return Mock.raidTargets and Mock.raidTargets[unit] end
	_G.UnitFrameUtil = {
		GetUnitPvPIndicatorDisplayInfo = Mock.SecureDelegate(function(unit, checkMercenary)
			assert(checkMercenary == true, "live PvP flags should account for mercenary mode")
			return Mock.pvpInfo[unit] or { pvpIconAtlas = "" }
		end),
	}
	-- Mock.guids[unit] overrides the state's GUIDs, as given.
	Mock.guids = {}
	_G.UnitHasIncomingResurrection = function(unit) return Mock.incomingResurrections[unit] or false end
	_G.UnitIsTapDenied = function() return false end
	-- Not on any threat list unless a spec says otherwise.
	_G.UnitThreatSituation = function() return nil end
	_G.UnitDetailedThreatSituation = function() end
	_G.C_PlayerInfo = _G.C_PlayerInfo or {}
	C_PlayerInfo.GetContentDifficultyCreatureForPlayer = function(unit)
		return Mock.difficulties[unit] or Enum.RelativeContentDifficulty.Fair
	end
	-- Minimal engine-side calculation for live previews: secret, non-nil
	-- results filled by UnitGetDetailedHealPrediction.
	_G.CreateUnitHealPredictionCalculator = function()
		return {
			SetMaximumHealthMode = function(self, mode) self.maximumMode = mode end,
			SetDamageAbsorbClampMode = function(self, mode) self.damageAbsorbMode = mode end,
			GetMaximumHealth = function(self)
				return Secret(self.max + (self.maximumMode == Enum.UnitMaximumHealthMode.WithAbsorbs and self.absorb or 0))
			end,
			GetCurrentHealth = function(self) return Secret(self.current) end,
			SetIncomingHealClampMode = function(self, mode) self.incomingClampMode = mode end,
			SetIncomingHealOverflowPercent = function(self, percent) self.incomingOverflow = percent end,
			GetIncomingHealOverflowPercent = function(self) return self.incomingOverflow or 1.05 end,
			-- Missing health clamps to the room left up to maximum health times the
			-- overflow ratio, maximum health to maximum health. Without a configured
			-- mode the amount is unclamped and the flag false, as before.
			GetIncomingHeals = function(self)
				local room
				if self.incomingClampMode == Enum.UnitIncomingHealClampMode.MissingHealth then
					room = math.max(0, self.max * self:GetIncomingHealOverflowPercent() - self.current)
				elseif self.incomingClampMode == Enum.UnitIncomingHealClampMode.MaximumHealth then
					room = self.max
				end
				local amount = room and math.min(self.heal, room) or self.heal
				local clamped = room ~= nil and self.heal > room
				return Secret(amount), Secret(0), Secret(amount), Secret(clamped)
			end,
			GetDamageAbsorbs = function(self) return Secret(self.absorb), false end,
			GetHealAbsorbs = function(self) return Secret(self.healAbsorb), false end,
		}
	end
	_G.UnitGetDetailedHealPrediction = function(unit, _, calculator)
		calculator.max = UnitHealthMax(unit).secretValue
		calculator.current = UnitHealth(unit).secretValue
		calculator.heal = (UnitGetIncomingHeals(unit) or Secret(0)).secretValue
		calculator.absorb = UnitGetTotalAbsorbs(unit).secretValue
		calculator.healAbsorb = UnitGetTotalHealAbsorbs(unit).secretValue
	end
	-- Combo points the player has on the target (Mock.comboPoints), secret
	-- like other power values.
	Mock.comboPoints = 0
	_G.GetComboPoints = function() return Secret(Mock.comboPoints) end
	-- The restricted client's units: a secret sample unit (wowmock/state.lua).
	State.Install(Mock, State.RESTRICTED_SAMPLE, true)
	MinimapEngine.InstallTooltipInfo()
	RunExtensions("installUI")
	Mock.EnforceAPI()
end

return Mock
