--[[
Client data the mock installs: GlobalStrings and the GlobalColor table of the
build wowmock/api.lua pins, from clientdata/globals/<build>.lua, and its atlas
table, from clientdata/atlases/<build>.lua (scripts/global_tables.py and
scripts/atlas_catalog.py generate them from the wago.tools exports pinned in
clientdata/<flavor>.json).

The lib's tables keep only the strings and atlases wowmock, its fixtures and
the Blizzard addons it loads use. A host adds its own subsets (--scan of
either script) once with ClientData.Add(path); every Mock.Install then knows
those strings and atlases too.

  ClientData.Strings()   { [BaseTag] = text } of the lib's table and the added ones
  ClientData.Colors()    C_UIColor.GetColors(): { baseTag, color = { r, g, b, a } } in ID order
  ClientData.Atlas(name) the atlas's own name and { file, width, height, left, right, top,
                         bottom, tilesH, tilesV }, looked up case-insensitively like the client
]]
local API = require("wowmock.api")

local ClientData = {}

local function Root()
	local source = debug.getinfo(1, "S").source
	return source:match("^@(.*)/wowmock/[^/]+$") or "."
end

ClientData.PATH = Root() .. "/clientdata/globals/" .. API.DEFAULT_BUILD .. ".lua"
ClientData.ATLAS_PATH = Root() .. "/clientdata/atlases/" .. API.DEFAULT_BUILD .. ".lua"

local BUILD = API.DEFAULT_BUILD:match("%-([%d.]+)$")
local tables = {}
local added = {}
local atlases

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
	atlases = nil
end

function ClientData.Strings()
	local strings = {}
	for name, text in pairs(Read(ClientData.PATH).strings) do strings[name] = text end
	for _, path in ipairs(added) do
		for name, text in pairs(Read(path).strings or {}) do strings[name] = text end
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

local function Atlases()
	if not atlases then
		atlases = {}
		for _, path in ipairs({ ClientData.ATLAS_PATH, unpack(added) }) do
			for name, info in pairs(Read(path).atlases or {}) do
				atlases[name:lower()] = { name = name, info = info }
			end
		end
	end
	return atlases
end

function ClientData.Atlas(name)
	local entry = type(name) == "string" and Atlases()[name:lower()]
	if entry then return entry.name, entry.info end
	return nil
end

return ClientData
