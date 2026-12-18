--[[
Blizzard's own addons from the pinned Gethe/wow-ui-source checkout, loaded on
the mock through wowmock.loader. Nothing from the checkout is committed: it
lives in the library's .client-source/<flavor>/, and Blizzard.Sync() checks out
the commit clientdata/<flavor>.json pins when it is missing or another one
(bash scripts/update-client-source.sh --sync). WUT_CLIENT_SOURCE names another
checkout of that commit instead.

Mock.Install loads Blizzard.DEFAULT (Blizzard_SharedXMLBase, Blizzard_SharedXML,
Blizzard_StaticPopup and their dependencies) on every install, and the static
popup frames at the first StaticPopup_Show.

Blizzard TOCs use directives addon TOCs don't: [Family] and [Game] path
placeholders, and per-file [AllowLoadGameType ...], [ExcludeLoadGameType ...]
and [AllowLoadEnvironment ...] tags, and [AllowLoad game|glue|both]. Forever is the camelot game of the
mainline family, loaded in the game (Global) environment.

  Blizzard.Load("Blizzard_SharedXMLGame")   dependencies first, errors on a failure
  Blizzard.Load(name, { survey = true })    keeps going and returns every failure
  Blizzard.Load(name, { files = { ... } })  only these files of its TOC, in TOC
                                            order, without dependencies

TOCs that name dependencies with "## Dep:" lines (Blizzard_Minimap) load
without them. Blizzard_Minimap needs only Blizzard's Settings table first:

  Blizzard.Load("Blizzard_Settings_Shared", { files = { "Blizzard_Settings.lua" } })
  Blizzard.Load("Blizzard_Minimap")

Blizzard's TradeFrame and the files it needs load with one call:

  Blizzard.LoadTradeFrame()
]]
local Mock = require("wowmock")
local Loader = require("wowmock.loader")

local function Root()
	local source = debug.getinfo(1, "S").source
	return source:match("^@(.*)/wowmock/[^/]+$") or "."
end

local ROOT = Root()
local SOURCE = os.getenv("WUT_CLIENT_SOURCE") or ROOT .. "/.client-source/forever"

local Blizzard = {
	source = SOURCE,
	dir = SOURCE .. "/Interface/AddOns",
	DEFAULT_DIR = SOURCE .. "/Interface/AddOns",
	family = "Mainline",
	game = "Camelot",
	gameTypes = { mainline = true, camelot = true },
	environment = "Global",
	-- Files tagged [AllowLoad glue] are the login screen's.
	allowLoad = "game",
	-- Blizzard_GamepadSmartNavigation: Blizzard_Menu's elements call it.
	DEFAULT = { "Blizzard_SharedXMLBase", "Blizzard_SharedXML", "Blizzard_GamepadSmartNavigation", "Blizzard_StaticPopup" },
	-- The static popup frames (StaticPopup1 to 4) from Blizzard_StaticPopup_Game, and the
	-- addons its TOC needs for them. They load at the first StaticPopup_Show: building
	-- them takes longer than the rest of an install.
	DIALOG_ADDONS = { "Blizzard_ItemButton", "Blizzard_AutoComplete", "Blizzard_MoneyFrame",
		"Blizzard_AccessibilityTemplates", "Blizzard_GameMenuEsc", "Blizzard_GamepadSharedUtility" },
	DIALOG_FILES = { "GameDialog.lua", "Mainline/GameDialog.lua", "GameDialog.xml" },
	-- false: Mock.Install leaves Blizzard.DEFAULT out (scripts/blizzard-survey.lua).
	loadDefault = true,
}

local function Exists(path)
	local handle = io.open(path)
	if handle then handle:close() end
	return handle ~= nil
end

local function Words(text)
	local words = {}
	for word in (text or ""):gmatch("[^,%s]+") do words[#words + 1] = word:lower() end
	return words
end

local function AnyGameType(text)
	for _, word in ipairs(Words(text)) do
		if Blizzard.gameTypes[word] then return true end
	end
	return false
end

-- Whether the tags after a TOC line ("[AllowLoadGameType mainline]") let it load.
local function Allowed(tags)
	for tag, value in tags:gmatch("%[(%a+)%s+([^%]]*)%]") do
		if tag == "AllowLoadGameType" and not AnyGameType(value) then return false end
		if tag == "ExcludeLoadGameType" and AnyGameType(value) then return false end
		if tag == "AllowLoadEnvironment" and value:lower() ~= Blizzard.environment:lower() then return false end
		if tag == "AllowLoad" and value:lower() ~= "both" and value:lower() ~= Blizzard.allowLoad then return false end
	end
	return true
end

-- The TOC of the addon folder `name`: its plain TOC, else its family's
-- (Blizzard_WorldMap ships only Blizzard_WorldMap_Mainline.toc), or nil.
local function TocPath(name)
	for _, file in ipairs({ name .. ".toc", name .. "_" .. Blizzard.family .. ".toc" }) do
		local path = Blizzard.dir .. "/" .. name .. "/" .. file
		if Exists(path) then return path end
	end
end

-- { files, dependencies, allowed } of an addon's TOC; files are full paths.
function Blizzard.Toc(name)
	local dir = Blizzard.dir .. "/" .. name
	local toc = { files = {}, dependencies = {}, allowed = true }
	local path = assert(TocPath(name), "no TOC for " .. name)
	for line in io.lines(path) do
		line = line:gsub("\r", ""):gsub("^%s+", ""):gsub("%s+$", "")
		local key, value = line:match("^##%s*([%w_]+)%s*:%s*(.*)$")
		if key == "Dependencies" or key == "RequiredDep" then
			for dependency in value:gmatch("[^,%s]+") do toc.dependencies[#toc.dependencies + 1] = dependency end
		elseif key == "AllowLoadGameType" then
			toc.allowed = AnyGameType(value)
		elseif line ~= "" and not line:match("^#") then
			local file, tags = line:match("^(.-)%s*(%[%a+%s.*)$")
			file = file or line
			if Allowed(tags or "") then
				file = file:gsub("%[Family%]", Blizzard.family):gsub("%[Game%]", Blizzard.game):gsub("\\", "/")
				toc.files[#toc.files + 1] = dir .. "/" .. file
			end
		end
	end
	return toc
end

local foldersByDir = {}

-- The addon folder in Blizzard.dir for `name`, or nil: TOCs name their
-- dependencies in any case.
function Blizzard.Folder(name)
	if TocPath(name) then return name end
	local folders = foldersByDir[Blizzard.dir]
	if not folders then
		folders = {}
		local list = io.popen('ls "' .. Blizzard.dir .. '"')
		for folder in list:lines() do folders[folder:lower()] = folder end
		list:close()
		foldersByDir[Blizzard.dir] = folders
	end
	return folders[name:lower()]
end

-- Whether `path` ends in one of `files` ("Backdrop.xml", "Mainline/NineSliceLayouts.lua").
local function Listed(path, files)
	for _, file in ipairs(files) do
		if path:sub(-#file - 1) == "/" .. file then return true end
	end
	return false
end

-- Like the client, Blizzard's files load as secure code (Mock.RunUntainted).
local function LoadOne(path, name, ns, report)
	if not report then return Mock.RunUntainted(Loader.LoadFile, path, name, ns) end
	local ok, err = pcall(Mock.RunUntainted, Loader.LoadFile, path, name, ns)
	if not ok then report[#report + 1] = { addon = name, file = path, error = tostring(err) } end
end

local function ReadAll(path)
	local handle = io.open(path)
	if not handle then return nil end
	local text = handle:read("*a")
	handle:close()
	return text
end

-- The wow-ui-source commit clientdata/forever.json pins.
function Blizzard.PinnedCommit()
	local pin = assert(ReadAll(ROOT .. "/clientdata/forever.json"), "clientdata/forever.json is missing")
	return assert(pin:match('"wowUiSource"%s*:%s*{.-"commit"%s*:%s*"(%x+)"'), "clientdata/forever.json pins no commit")
end

local function CheckedOut()
	return (ReadAll(Blizzard.source .. "/.git/HEAD") or ""):match("^(%x+)")
end

-- os.execute's success in Lua 5.1 (0) and later (true).
local function Run(command)
	local result = os.execute(command)
	return result == 0 or result == true
end

local synced = false

-- Checks out the pinned commit into the library's .client-source once per
-- process; parallel spec processes wait for the first one. A checkout from
-- WUT_CLIENT_SOURCE is used as it is.
function Blizzard.Sync()
	if synced then return end
	if Blizzard.source ~= ROOT .. "/.client-source/forever" or CheckedOut() == Blizzard.PinnedCommit() then
		assert(Exists(Blizzard.dir), Blizzard.dir .. " is missing: run bash scripts/update-client-source.sh --sync")
		synced = true
		return
	end
	local lock = ROOT .. "/.client-source.lock"
	for _ = 1, 3000 do
		if Run('mkdir "' .. lock .. '" 2>/dev/null') then break end
		os.execute("sleep 0.2")
	end
	local ok = CheckedOut() == Blizzard.PinnedCommit()
		or Run('bash "' .. ROOT .. '/scripts/update-client-source.sh" --sync >&2')
	os.execute('rmdir "' .. lock .. '"')
	assert(ok, "cannot check out the pinned wow-ui-source: run bash scripts/update-client-source.sh --sync")
	synced = true
end

local function noop() end

local function SecureCopy(value)
	if type(value) ~= "table" or Mock.IsSecret(value) then return value end
	local copy = {}
	for key, field in pairs(value) do copy[SecureCopy(key)] = SecureCopy(field) end
	return copy
end

-- A nil mixin is a file loaded before the one that defines it
-- (Blizzard_GameTooltip's GameTooltip.lua before TooltipDataHandler.lua).
local function Mixin(object, ...)
	for i = 1, select("#", ...) do
		local mixin = select(i, ...)
		if type(mixin) ~= "table" then
			error("Mixin: mixin " .. i .. " is " .. type(mixin) .. ": load the file that defines it first", 2)
		end
		for key, value in pairs(mixin) do object[key] = value end
	end
	return object
end

-- Engine functions Blizzard's Lua calls while it loads, defined in C by the
-- client. Each is set only where the mock has none.
local ENGINE = {
	Mixin = Mixin,
	CreateFromMixins = function(...) return Mixin({}, ...) end,
	CreateSecureDelegate = function(fn) return Mock.SecureDelegate(fn) end,
	AddSourceLocationExclude = noop,
	GetCurrentEnvironment = function() return _G end,
	GetGlobalEnvironment = function() return _G end,
	forceinsecure = noop,
	secureexecuterange = function(list, fn, ...)
		for key, value in pairs(list) do fn(key, value, ...) end
	end,
	IsShiftKeyDown = function() return false end,
	IsControlKeyDown = function() return false end,
	IsAltKeyDown = function() return false end,
	IsMetaKeyDown = function() return false end,
	-- The mock has no gamepad: ShowUIPanel never hands the cursor to it.
	CanAutoSetGamePadCursorControl = function() return false end,
	SetGamePadCursorControl = noop,
	-- No shop window is open, so ShowUIPanel may show a panel.
	C_CatalogShop = { IsShop2Enabled = function() return false end },
	-- The secure environment's helpers. The mock's objects have one table, so
	-- the forbidden table is the object; secretwrap keeps values as they are.
	GetForbiddenObjectTable = function(object) return object end,
	secretwrap = function(...) return ... end,
	securecopy = SecureCopy,
	mapvalues = function(fn, ...)
		local mapped = {}
		for i = 1, select("#", ...) do mapped[i] = fn((select(i, ...))) end
		return unpack(mapped, 1, select("#", ...))
	end,
	-- Blizzard_ScriptErrors hands the client its error frame. Mock.errors is
	-- the mock's error frame, so only an addon's handler is kept. The mock
	-- keeps raising errors (geterrorhandler stays error), so specs see them,
	-- and calls the handler only with Mock.collectErrors.
	import = function(name) return Loader.Import(name) end,
	seterrorhandler = function(handler)
		if not Mock.loadingBlizzard then Mock.errorHandler = handler end
	end,
}

-- Each addon's private table (the `...` of its files), by folder, shared by
-- every Blizzard.Load of it until the next install.
local namespaces = {}

local function Namespace(folder)
	namespaces[folder] = namespaces[folder] or {}
	return namespaces[folder]
end

-- Adds the engine functions Blizzard's Lua calls while it loads. Mock.Install
-- calls it before it loads Blizzard.DEFAULT.
function Blizzard.Install()
	namespaces = {}
	for name, fn in pairs(ENGINE) do
		if rawget(_G, name) == nil then _G[name] = fn end
	end
end

-- Loads Blizzard.DEFAULT from the pinned source, whatever Blizzard.dir names.
-- Runs `load` on the pinned source as Blizzard's code (Mock.loadingBlizzard).
local function LoadPinned(load)
	local dir, loading = Blizzard.dir, Mock.loadingBlizzard
	Blizzard.dir, Mock.loadingBlizzard = Blizzard.DEFAULT_DIR, true
	local ok, err = pcall(load)
	Blizzard.dir, Mock.loadingBlizzard = dir, loading
	if not ok then error(err, 0) end
end

function Blizzard.LoadDialogFrames()
	LoadPinned(function()
		for _, name in ipairs(Blizzard.DIALOG_ADDONS) do Blizzard.Load(name) end
		Blizzard.Load("Blizzard_StaticPopup_Game", { files = Blizzard.DIALOG_FILES })
	end)
end

--[[
Blizzard's TradeFrame (Blizzard_UIPanels_Game's Mainline/TradeFrame.lua and
.xml) and what it needs first: GameTooltip_Hide (Blizzard_GameTooltip's
GameTooltip.lua after TooltipDataHandler.lua), item buttons, money frames and
ShowUIPanel (Blizzard_UIParentPanelManager and its "## Dep:" addons). Loads
once per Mock.Install and returns TradeFrame.
]]
-- GameTooltip_Hide and the other GameTooltip.lua functions, after the
-- TooltipDataHandler they use.
local function LoadGameTooltipLua()
	Blizzard.Load("Blizzard_SharedXMLGame", { files = { "Tooltip/TooltipDataHandler.lua" } })
	Blizzard.Load("Blizzard_GameTooltip", { files = { "Mainline/GameTooltip.lua" } })
end

-- Blizzard_Settings_Shared whole (Settings.RegisterAddOnCategory and the
-- settings panel's controls) and the addons it needs first, in load order.
Blizzard.SETTINGS_ADDONS = { "Blizzard_ItemButton", "Blizzard_MoneyFrame", "Blizzard_GameMenuEsc",
	"Blizzard_ManagedFrameSystem", "Blizzard_UIParentPanelManager", "Blizzard_GamepadSharedUtility",
	"Blizzard_Settings_Shared" }

Blizzard.TRADE_ADDONS = { "Blizzard_ItemButton", "Blizzard_MoneyFrame", "Blizzard_GameMenuEsc",
	"Blizzard_ManagedFrameSystem", "Blizzard_UIParentPanelManager", "Blizzard_GamepadSoftCursor" }

function Blizzard.LoadTradeFrame()
	if rawget(_G, "TradeFrame") then return TradeFrame end
	LoadPinned(function()
		LoadGameTooltipLua()
		Blizzard.Load("Blizzard_FrameXMLUtil", { files = { "Camelot/NameUtil.lua" } })
		Blizzard.Load("Blizzard_UnitFrame", { files = { "Mainline/UnitFrame.lua" } })
		for _, name in ipairs(Blizzard.TRADE_ADDONS) do Blizzard.Load(name) end
		Blizzard.Load("Blizzard_UIPanels_Game", { files = { "Mainline/TradeFrame.lua", "Mainline/TradeFrame.xml" } })
	end)
	return TradeFrame
end

--[[
Blizzard's world map (Blizzard_WorldMap and its map canvas and data
providers) and what it needs first: GameTooltip.lua, the panel manager for ShowUIPanel,
the gamepad SoftCursor the canvas asks,
Blizzard_FrameXMLUtil (MapUtil, QuestUtils, QuestSuperTracking),
PlayerMovementFrameFader (Blizzard_FrameXMLBase), Blizzard_ObjectAPI (QuestCache), the quest pins' WorldMapPOIQuantizer and BountyFrameType, and the
QuestMapFrame the map attaches (Blizzard_UIPanels_Game), the zone navigation bar (Blizzard_FrameXML's
NavigationBar), SlashCommandUtil (Blizzard_ChatFrameBase's
slash commands, for the map pin command) and Blizzard_POIButton's files
(its POIButtonMixin; the map data providers use it without naming it in
their TOCs). Loads once per Mock.Install and returns WorldMapFrame.
]]
Blizzard.WORLD_MAP_ADDONS = { "Blizzard_ItemButton", "Blizzard_MoneyFrame", "Blizzard_GameMenuEsc",
	"Blizzard_ManagedFrameSystem", "Blizzard_UIParentPanelManager", "Blizzard_GamepadSoftCursor" }

function Blizzard.LoadWorldMap()
	if rawget(_G, "WorldMapFrame") then return WorldMapFrame end
	LoadPinned(function()
		LoadGameTooltipLua()
		for _, name in ipairs(Blizzard.WORLD_MAP_ADDONS) do Blizzard.Load(name) end
		Blizzard.Load("Blizzard_ObjectAPI")
		Blizzard.Load("Blizzard_FrameXMLUtil")
		Blizzard.Load("Blizzard_FrameXMLBase", { files = { "PlayerMovementFrameFader.lua" } })
		-- Its own files only, before QuestMapFrame.xml uses its templates: its TOC's Blizzard_FrameXMLBase is not needed for the mixins.
		Blizzard.Load("Blizzard_POIButton", { files = { "POIButtonHighlightManager.lua", "POIButtonUtil.lua", "POIButton.lua",
			"POIButton.xml", "POIButtonOwner.lua", "POIButtonOwner.xml" } })
		Blizzard.Load("Blizzard_UIPanels_Game", { files = { "Shared/WorldMapPOIQuantizer.lua", "Mainline/WorldMapBountyBoard.lua",
			"Camelot/QuestMapFrameOverrides.lua", "Mainline/QuestMapFrame.lua", "Mainline/QuestMapFrame.xml" } })
		Blizzard.Load("Blizzard_FrameXML", { files = { "Mainline/NavigationBar.lua", "Mainline/NavigationBar.xml" } })
		Blizzard.Load("Blizzard_ChatFrameBase", { files = { "Shared/SlashCommandsRegistry.lua", "Shared/SlashCommands.lua" } })
		Blizzard.Load("Blizzard_WorldMap")
	end)
	-- The micro menu (Blizzard_MicroMenu) is not loaded: the map's calls to
	-- update its buttons do nothing.
	if not rawget(_G, "UpdateMicroButtons") then _G.UpdateMicroButtons = function() end end
	return WorldMapFrame
end

function Blizzard.LoadDefault()
	if not Blizzard.loadDefault then return end
	LoadPinned(function()
		for _, name in ipairs(Blizzard.DEFAULT) do Blizzard.Load(name) end
		-- UiMapPoint, which C_Map's waypoint functions take and return, and the
		-- CovenantCalling_* functions Blizzard_Minimap calls at login.
		Blizzard.Load("Blizzard_ObjectAPI", { files = { "Mainline/UiMapPoint.lua", "Mainline/CovenantCalling.lua" } })
	end)
	local show, loaded = StaticPopup_Show, false
	_G.StaticPopup_Show = function(...)
		if not loaded then
			loaded = true
			Blizzard.LoadDialogFrames()
		end
		return show(...)
	end
end

-- Loads `name` and the dependencies it can find, once per Mock.Install. With
-- options.survey every file runs under pcall: the result lists each failure
-- ({ addon, file, error }) and each dependency missing from the checkout.
function Blizzard.Load(name, options)
	options = options or {}
	Blizzard.Sync()
	local report = options.survey and (options.report or { missing = {} }) or nil
	local folder = Blizzard.Folder(name)
	if not folder then
		if report then report.missing[#report.missing + 1] = name; return report end
		error("no Blizzard addon " .. name, 2)
	end
	local toc = Blizzard.Toc(folder)
	if options.files then
		for _, path in ipairs(toc.files) do
			if Listed(path, options.files) then LoadOne(path, folder, Namespace(folder), report) end
		end
		return report
	end
	if Mock.loadedAddons[folder] then return report end
	Mock.loadedAddons[folder] = true
	for _, dependency in ipairs(toc.dependencies) do
		Blizzard.Load(dependency, { survey = options.survey, report = report })
	end
	for _, path in ipairs(toc.files) do LoadOne(path, folder, Namespace(folder), report) end
	return report
end

return Blizzard
