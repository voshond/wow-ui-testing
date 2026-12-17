--[[
Loads Blizzard addons from the pinned wow-ui-source checkout on the mock, file
by file, and reports which files fail and which names they miss.

  luajit scripts/blizzard-survey.lua [--json out.json] [Addon ...]

Default addons: Blizzard_SharedXMLBase and Blizzard_SharedXML (with their
dependencies). Run `bash scripts/update-client-source.sh --sync` first.
Each missing name is classed against the API snapshot: "api" (a documented
client function or namespace), "engine" (an undocumented function Blizzard
code calls), "lua" (a global another Blizzard file defines) or "unknown".
]]
package.path = "./?.lua;./?/init.lua;" .. package.path
local Mock = require("wowmock")
local Blizzard = require("wowmock.blizzard")
local API = Mock.API

local addons, jsonPath = {}, nil
local i = 1
while arg[i] do
	if arg[i] == "--json" then jsonPath = arg[i + 1]; i = i + 1 else addons[#addons + 1] = arg[i] end
	i = i + 1
end
if #addons == 0 then addons = { "Blizzard_SharedXMLBase", "Blizzard_SharedXML" } end

local namespaces = {}
for name in pairs(API.Snapshot().functions) do
	local namespace = name:match("^([%w_]+)%.")
	if namespace then namespaces[namespace] = true end
end

local function Class(name)
	if API.Function(name) or namespaces[name] then return "api" end
	if API.EngineLua(name) or API.Called(name) then return "engine" end
	if API.LuaGlobal(name) then return "lua" end
	return "unknown"
end

local root = Blizzard.dir .. "/"
local function Short(path) return (path:gsub("^@", ""):gsub("^" .. root:gsub("%p", "%%%0"), "")) end

-- The survey loads the addons itself, file by file.
Blizzard.loadDefault = false
Mock.Install()
Mock.InstallUI()

-- Nil global reads per Blizzard file, while loading.
local reads = {}
setmetatable(_G, { __index = function(_, key)
	local info = debug.getinfo(2, "S")
	local source = info and info.source or ""
	if source:find(root, 1, true) then
		local file = Short(source):gsub(" On%a+$", "")
		reads[file] = reads[file] or {}
		reads[file][key] = true
	end
	return nil
end })

local started = os.clock()
local report = { missing = {} }
for _, addon in ipairs(addons) do Blizzard.Load(addon, { survey = true, report = report }) end
local seconds = os.clock() - started
setmetatable(_G, nil)

-- The name an error is about: a global, a field or a method.
local function Needed(message)
	local kind, name = message:match("attempt to %a+ (%a+) '([^']+)'")
	if kind == "global" then return name, "global" end
	if kind == "method" then return name, "method" end
	if kind == "field" then return name, "field" end
	return message:match("names no mixin (%S+)"), "mixin"
end

local failed, rows = {}, {}
for _, failure in ipairs(report) do
	local file = Short(failure.file)
	failed[file] = true
	local message = failure.error:gsub("^[^:]+:%d+: ", ""):match("^[^\n]*")
	local name, kind = Needed(message)
	rows[#rows + 1] = { addon = failure.addon, file = file, error = message, name = name, kind = kind,
		class = name and kind == "global" and Class(name) or kind }
end

local files = {}
for addon in pairs(Mock.loadedAddons) do
	if Blizzard.Folder(addon) then
		for _, path in ipairs(Blizzard.Toc(addon).files) do
			local file = Short(path)
			files[#files + 1] = { addon = addon, file = file, ok = not failed[file] }
		end
	end
end
table.sort(files, function(a, b) return a.file < b.file end)

local missing = {}
for file, names in pairs(reads) do
	for name in pairs(names) do
		local entry = missing[name] or { name = name, class = Class(name), files = {} }
		entry.files[#entry.files + 1] = file
		missing[name] = entry
	end
end
local missingList = {}
for _, entry in pairs(missing) do missingList[#missingList + 1] = entry end
table.sort(missingList, function(a, b) return a.name < b.name end)

-- Documented API functions the loaded files call (`Name(` or `C_Ns.Name(` in
-- their text), and the ones the mock does not define.
local function Defined(name)
	local namespace, key = name:match("^([%w_]+)%.([%w_]+)$")
	if namespace then
		local owner = rawget(_G, namespace)
		return type(owner) == "table" and rawget(owner, key) ~= nil
	end
	return rawget(_G, name) ~= nil
end
local called, apiMissing = {}, {}
for _, file in ipairs(files) do
	local handle = io.open(root .. file.file)
	if handle then
		for name in handle:read("*a"):gmatch("([%a_][%w_]*%.?[%w_]*)%s*%(") do
			if API.Function(name) and not called[name] then
				called[name] = true
				if not Defined(name) then apiMissing[#apiMissing + 1] = name end
			end
		end
		handle:close()
	end
end
table.sort(apiMissing)
local calledCount = 0
for _ in pairs(called) do calledCount = calledCount + 1 end

-- Widget methods the mock recorded without implementing, by name.
local recorded, recordedList = {}, {}
for _, object in ipairs(Mock.objects or {}) do
	for _, call in ipairs(rawget(object, "__calls") or {}) do
		if not recorded[call[1]] then recordedList[#recordedList + 1] = call[1] end
		recorded[call[1]] = (recorded[call[1]] or 0) + 1
	end
end
table.sort(recordedList)

local okCount = 0
for _, file in ipairs(files) do if file.ok then okCount = okCount + 1 end end
local byClass = {}
for _, entry in ipairs(missingList) do byClass[entry.class] = (byClass[entry.class] or 0) + 1 end

io.write(string.format("loaded in %.3f s: %d of %d files ok, %d failed", seconds, okCount, #files, #rows), "\n")
io.write(string.format("nil global reads: %d names (api %d, engine %d, lua %d, unknown %d)", #missingList,
	byClass.api or 0, byClass.engine or 0, byClass.lua or 0, byClass.unknown or 0), "\n")
io.write(string.format("documented API functions called: %d, missing from the mock: %d", calledCount, #apiMissing), "\n")
io.write(string.format("widget methods recorded, not implemented: %d", #recordedList), "\n")
if #report.missing > 0 then io.write("dependencies not in the checkout: ", table.concat(report.missing, ", "), "\n") end
for _, row in ipairs(rows) do
	io.write(string.format("FAIL %-60s %s", row.file, row.error), "\n")
end

if jsonPath then
	local function Encode(value)
		local kind = type(value)
		if kind == "table" then
			if #value > 0 or next(value) == nil then
				local parts = {}
				for _, item in ipairs(value) do parts[#parts + 1] = Encode(item) end
				return "[" .. table.concat(parts, ",") .. "]"
			end
			local keys, parts = {}, {}
			for key in pairs(value) do keys[#keys + 1] = key end
			table.sort(keys)
			for _, key in ipairs(keys) do parts[#parts + 1] = string.format("%q:%s", key, Encode(value[key])) end
			return "{" .. table.concat(parts, ",") .. "}"
		elseif kind == "string" then
			return '"' .. value:gsub('[%c"\\]', function(c) return string.format("\\u%04x", c:byte()) end) .. '"'
		end
		return tostring(value)
	end
	local handle = assert(io.open(jsonPath, "w"))
	handle:write(Encode({ seconds = seconds, files = files, failures = rows, missing = missingList,
		absent = report.missing, apiCalled = calledCount, apiMissing = apiMissing, recorded = recorded }))
	handle:close()
end
