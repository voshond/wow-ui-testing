--[[
Client data the mock installs: GlobalStrings and the GlobalColor table of the
build wowmock/api.lua pins, from clientdata/globals/<build>.lua, and its atlas
table, from clientdata/atlases/<build>.lua, its maps, from
clientdata/maps/<build>.lua, and its interface file IDs, from
clientdata/files/<build>.lua (scripts/global_tables.py, scripts/atlas_catalog.py,
scripts/map_tables.py and scripts/file_tables.py generate them from the
wago.tools exports pinned in clientdata/<flavor>.json).

The lib's tables keep only the strings, atlases, maps and files wowmock, its
specs, fixtures and the Blizzard addons it loads use. A host adds its own
subsets (--scan of any script) once with ClientData.Add(path); every
Mock.Install then knows those strings, atlases, maps and files too.

  ClientData.Strings()   { [BaseTag] = text } of the lib's table and the added ones
  ClientData.Colors()    C_UIColor.GetColors(): { baseTag, color = { r, g, b, a } } in ID order
  ClientData.Atlas(name) the atlas's own name and { file, width, height, left, right, top,
                         bottom, tilesH, tilesV }, looked up case-insensitively like the client
  ClientData.Maps()      { maps = { [uiMapID] = row }, assignments = { [ID] = row }, areas = { [areaID] = row } }
                         of the lib's table and the added ones (rows as clientdata/maps/ describes them)
  ClientData.FileID(path) the file data ID of an interface file path (either slash, any case,
                         with or without its extension), or nil
]]
local API = require("wowmock.api")

local ClientData = {}

local function Root()
	local source = debug.getinfo(1, "S").source
	return source:match("^@(.*)/wowmock/[^/]+$") or "."
end

ClientData.PATH = Root() .. "/clientdata/globals/" .. API.DEFAULT_BUILD .. ".lua"
ClientData.ATLAS_PATH = Root() .. "/clientdata/atlases/" .. API.DEFAULT_BUILD .. ".lua"
ClientData.MAPS_PATH = Root() .. "/clientdata/maps/" .. API.DEFAULT_BUILD .. ".lua"
ClientData.FILES_PATH = Root() .. "/clientdata/files/" .. API.DEFAULT_BUILD .. ".lua"

local BUILD = API.DEFAULT_BUILD:match("%-([%d.]+)$")
local tables = {}
local added = {}
local atlases, maps, files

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
	atlases, maps, files = nil, nil, nil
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

function ClientData.Maps()
	if not maps then
		maps = { maps = {}, assignments = {}, areas = {} }
		for _, path in ipairs({ ClientData.MAPS_PATH, unpack(added) }) do
			local data = Read(path)
			for key, rows in pairs(maps) do
				for id, row in pairs(data[key] or {}) do rows[id] = row end
			end
		end
	end
	return maps
end

-- Lower case, backslashes, no extension: the key file tables use.
local function FileKey(path)
	return (path:gsub("/", "\\"):lower():gsub("%.%w+$", ""))
end

function ClientData.FileID(path)
	if type(path) ~= "string" then return nil end
	if not files then
		files = {}
		for _, source in ipairs({ ClientData.FILES_PATH, unpack(added) }) do
			for key, id in pairs(Read(source).files or {}) do files[key] = id end
		end
	end
	return files[FileKey(path)]
end

return ClientData
