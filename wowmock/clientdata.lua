--[[
Client data the mock installs: GlobalStrings and the GlobalColor table of the
build wowmock/api.lua pins, from clientdata/globals/<build>.lua
(scripts/global_tables.py generates it from the wago.tools exports pinned in
clientdata/<flavor>.json).

The lib's table keeps only the strings wowmock, its fixtures and the Blizzard
addons it loads use. A host adds its own subset (global_tables.py --scan) once
with ClientData.Add(path); every Mock.Install then defines those strings too.

  ClientData.Strings()   { [BaseTag] = text } of the lib's table and the added ones
  ClientData.Colors()    C_UIColor.GetColors(): { baseTag, color = { r, g, b, a } } in ID order
]]
local API = require("wowmock.api")

local ClientData = {}

local function Root()
	local source = debug.getinfo(1, "S").source
	return source:match("^@(.*)/wowmock/[^/]+$") or "."
end

ClientData.PATH = Root() .. "/clientdata/globals/" .. API.DEFAULT_BUILD .. ".lua"

local BUILD = API.DEFAULT_BUILD:match("%-([%d.]+)$")
local tables = {}
local added = {}

local function Read(path)
	if not tables[path] then
		local data = dofile(path)
		assert(data.build == BUILD, path .. " is for build " .. tostring(data.build) .. ", the mock pins " .. BUILD)
		tables[path] = data
	end
	return tables[path]
end

function ClientData.Add(path)
	Read(path)
	for _, known in ipairs(added) do
		if known == path then return end
	end
	added[#added + 1] = path
end

function ClientData.Strings()
	local strings = {}
	for name, text in pairs(Read(ClientData.PATH).strings) do strings[name] = text end
	for _, path in ipairs(added) do
		for name, text in pairs(Read(path).strings) do strings[name] = text end
	end
	return strings
end

function ClientData.Colors()
	local colors = {}
	for i, entry in ipairs(Read(ClientData.PATH).colors) do
		colors[i] = {
			baseTag = entry[1],
			color = { r = entry[2] / 255, g = entry[3] / 255, b = entry[4] / 255, a = entry[5] / 255 },
		}
	end
	return colors
end

return ClientData
