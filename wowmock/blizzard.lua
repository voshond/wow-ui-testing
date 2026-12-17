--[[
Blizzard's own addons from the pinned Gethe/wow-ui-source checkout, loaded on
the mock through wowmock.loader. `bash scripts/update-client-source.sh --sync`
checks it out into .client-source/<flavor>/; nothing from it is committed.

Blizzard TOCs use directives addon TOCs don't: [Family] and [Game] path
placeholders, and per-file [AllowLoadGameType ...], [ExcludeLoadGameType ...]
and [AllowLoadEnvironment ...] tags. Forever is the camelot game of the
mainline family, loaded in the game (Global) environment.

  Blizzard.Load("Blizzard_SharedXMLBase")   dependencies first, errors on a failure
  Blizzard.Load(name, { survey = true })    keeps going and returns every failure
  Blizzard.Load(name, { files = { ... } })  only these files of its TOC, in TOC
                                            order, without dependencies
]]
local Mock = require("wowmock")
local Loader = require("wowmock.loader")

local Blizzard = {
	dir = ".client-source/forever/Interface/AddOns",
	family = "Mainline",
	game = "Camelot",
	gameTypes = { mainline = true, camelot = true },
	environment = "Global",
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
	end
	return true
end

-- { files, dependencies, allowed } of an addon's TOC; files are full paths.
function Blizzard.Toc(name)
	local dir = Blizzard.dir .. "/" .. name
	local toc = { files = {}, dependencies = {}, allowed = true }
	for line in io.lines(dir .. "/" .. name .. ".toc") do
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
	if Exists(Blizzard.dir .. "/" .. name .. "/" .. name .. ".toc") then return name end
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

local function LoadOne(path, name, ns, report)
	if not report then return Loader.LoadFile(path, name, ns) end
	local ok, err = pcall(Loader.LoadFile, path, name, ns)
	if not ok then report[#report + 1] = { addon = name, file = path, error = tostring(err) } end
end

local function noop() end

local function Mixin(object, ...)
	for i = 1, select("#", ...) do
		for key, value in pairs((select(i, ...))) do object[key] = value end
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
	forceinsecure = noop,
	secureexecuterange = function(list, fn, ...)
		for key, value in pairs(list) do fn(key, value, ...) end
	end,
	IsShiftKeyDown = function() return false end,
	IsControlKeyDown = function() return false end,
	IsAltKeyDown = function() return false end,
	IsMetaKeyDown = function() return false end,
}

-- Adds the engine functions and every client enum from the API snapshot
-- (Mock.Install keeps only the enums its own code needs). Call it after
-- Mock.Install and before Blizzard.Load.
function Blizzard.Install()
	for name, fn in pairs(ENGINE) do
		if rawget(_G, name) == nil then _G[name] = fn end
	end
	for name, values in pairs(Mock.API.Snapshot().enums) do
		if not Enum[name] then
			Enum[name] = {}
			for field, value in pairs(values) do Enum[name][field] = value end
		end
	end
end

-- Loads `name` and the dependencies it can find, once per Mock.Install. With
-- options.survey every file runs under pcall: the result lists each failure
-- ({ addon, file, error }) and each dependency missing from the checkout.
function Blizzard.Load(name, options)
	options = options or {}
	assert(Exists(Blizzard.dir), Blizzard.dir .. " is missing: run bash scripts/update-client-source.sh --sync")
	local report = options.survey and (options.report or { missing = {} }) or nil
	local folder = Blizzard.Folder(name)
	if not folder then
		if report then report.missing[#report.missing + 1] = name; return report end
		error("no Blizzard addon " .. name, 2)
	end
	local toc = Blizzard.Toc(folder)
	if options.files then
		for _, path in ipairs(toc.files) do
			if Listed(path, options.files) then LoadOne(path, folder, {}, report) end
		end
		return report
	end
	if Mock.loadedAddons[folder] then return report end
	Mock.loadedAddons[folder] = true
	for _, dependency in ipairs(toc.dependencies) do
		Blizzard.Load(dependency, { survey = options.survey, report = report })
	end
	local ns = {}
	for _, path in ipairs(toc.files) do LoadOne(path, folder, ns, report) end
	return report
end

return Blizzard
