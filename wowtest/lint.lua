--[[
The global lint (wowtest --lint): every global an addon's Lua files read or
write, from LuaJIT's compiled bytecode, so scoping is exact.

A write is a problem unless the name is one of the addon's own globals: its
TOCs' SavedVariables and AddonCompartmentFunc functions, and the config's lint.globals (names, "*" matches any
text: "SLASH_MYADDON*"). A read is a problem unless the client has the name
(the API snapshot, Lua's base library, a frame Blizzard's XML names, or a
global wowmock defines), the
addon writes it, or the config allows it (lint.allow, same patterns).
Usually a problem is a missing `local` or a typo.

Writes through _G or setglobal are not seen.
]]
local Lint = {}

-- Lua 5.1's base library as the client has it (no io, os, package or debug).
Lint.LUA = {}
for name in ([[_G _VERSION assert collectgarbage error gcinfo getfenv getmetatable ipairs load loadstring
	newproxy next pairs pcall print rawequal rawget rawset select setfenv setmetatable tonumber tostring type
	unpack xpcall coroutine math string table bit]]):gmatch("%S+") do
	Lint.LUA[name] = true
end

local function Jit()
	local ok, util = pcall(require, "jit.util")
	if not ok then error("wowtest --lint needs LuaJIT (it reads the compiled bytecode), and this runs on " .. _VERSION, 0) end
	return util, require("jit.vmdef").bcnames, require("bit")
end

-- { { kind = "read" | "write", name, line } } of a compiled chunk and the
-- functions in it.
function Lint.Accesses(chunk)
	local util, names, bit = Jit()
	local accesses = {}
	local function Walk(fn)
		local pc = 1
		while true do
			local ins = util.funcbc(fn, pc)
			if not ins then break end
			local op = bit.band(ins, 0xff)
			local name = names:sub(op * 6 + 1, op * 6 + 4)
			if name == "GGET" or name == "GSET" then
				accesses[#accesses + 1] = {
					kind = name == "GGET" and "read" or "write",
					name = util.funck(fn, -bit.rshift(ins, 16) - 1),
					line = util.funcinfo(fn, pc).currentline,
				}
			end
			pc = pc + 1
		end
		for index = -1, -math.huge, -1 do
			local constant = util.funck(fn, index)
			if constant == nil then break end
			if type(constant) == "proto" then Walk(constant) end
		end
	end
	Walk(chunk)
	return accesses
end

-- A matcher for names and "*" patterns.
function Lint.Matcher(patterns)
	local exact, wildcards = {}, {}
	for _, pattern in ipairs(patterns) do
		if pattern:find("*", 1, true) then
			wildcards[#wildcards + 1] = "^" .. pattern:gsub("[%^%$%(%)%%%.%[%]%+%-%?]", "%%%0"):gsub("%*", ".*") .. "$"
		else
			exact[pattern] = true
		end
	end
	return function(name)
		if exact[name] then return true end
		for _, wildcard in ipairs(wildcards) do
			if name:find(wildcard) then return true end
		end
		return false
	end
end

-- The globals a TOC's text gives the addon: its SavedVariables (per
-- character too) and the functions the client calls by name
-- (AddonCompartmentFunc, ...OnEnter, ...OnLeave).
function Lint.TocGlobals(text)
	local names = {}
	for line in text:gmatch("[^\r\n]+") do
		local key, list = line:match("^##%s*([%w_]+)%s*:%s*(.*)$")
		if key and (key:find("^SavedVariables") or key:find("^AddonCompartmentFunc")) then
			for name in list:gmatch("[%w_]+") do names[#names + 1] = name end
		end
	end
	return names
end

-- The frames Blizzard's XML in `dir` makes by name (not templates): the
-- client has them as globals (WorldMapFrame, UIErrorsFrame).
function Lint.XmlFrameNames(dir)
	local names = {}
	local pipe = io.popen("grep -rhoE '<[A-Za-z]+ [^>]*name=\"[A-Za-z_][A-Za-z0-9_]*\"[^>]*>' --include='*.xml' "
		.. "'" .. dir:gsub("'", "'\\''") .. "' 2>/dev/null")
	for tag in pipe:lines() do
		if not tag:find('virtual="true"', 1, true) and not tag:find("^<Font") then
			names[tag:match('name="([%w_]+)"')] = true
		end
	end
	pipe:close()
	return names
end

-- The names the client has: the snapshot's functions, Blizzard Lua globals,
-- engine Lua additions and engine functions (each namespace by its first part).
function Lint.SnapshotNames(snapshot)
	local names = {}
	local function Add(name) names[name:match("^[^.:]+")] = true end
	for name in pairs(snapshot.functions) do Add(name) end
	for name in pairs(snapshot.lua.globals) do Add(name) end
	for name in pairs(snapshot.lua.builtins or {}) do Add(name) end
	for name in pairs(snapshot.lua.called) do
		if name:sub(1, 1) ~= ":" then Add(name) end
	end
	names.Enum, names.Constants = true, true
	return names
end

-- Checks `files` ({ path }). `options`: { known = { [name] = true }, own =
-- matcher, allow = matcher }. Returns the problems, { file, line, text },
-- in file and line order.
function Lint.Check(files, options)
	local accesses, written = {}, {}
	local problems = {}
	for _, file in ipairs(files) do
		local chunk, err = loadfile(file)
		if not chunk then
			problems[#problems + 1] = { file = file, line = 0, text = "does not compile: " .. err }
		else
			for _, access in ipairs(Lint.Accesses(chunk)) do
				access.file = file
				accesses[#accesses + 1] = access
				if access.kind == "write" then written[access.name] = true end
			end
		end
	end
	local reported = {}
	for _, access in ipairs(accesses) do
		local name, text = access.name, nil
		if access.kind == "write" and not options.own(name) and not options.allow(name) then
			text = "writes the global " .. name
		elseif access.kind == "read" and not (Lint.LUA[name] or options.known[name] or written[name]
			or options.own(name) or options.allow(name)) then
			text = "reads the unknown global " .. name
		end
		local key = text and access.file .. ":" .. access.line .. ":" .. text
		if key and not reported[key] then
			reported[key] = true
			problems[#problems + 1] = { file = access.file, line = access.line, text = text }
		end
	end
	local order = {}
	for index, file in ipairs(files) do order[file] = index end
	table.sort(problems, function(a, b)
		if a.file ~= b.file then return order[a.file] < order[b.file] end
		if a.line ~= b.line then return a.line < b.line end
		return a.text < b.text
	end)
	return problems
end

return Lint
