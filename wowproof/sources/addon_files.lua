-- Addon file paths (Interface\AddOns\<Addon>\Fonts\Font.ttf) to the local file
-- in that addon's folder, ignoring case like the client. An addon's folder is
-- the one a loader registered for it, else <Addon> in the working directory or
-- in .wut/addons (where fetch-wut puts third-party addons), else the working
-- directory itself when it is named <Addon> (a repository that is the addon).
local Raster = require("wowproof.raster")

local AddonFiles = { dirs = {}, roots = { ".", ".wut/addons" } }

local listings = {}
local function Listing(dir)
	local listing = listings[dir]
	if listing == nil then
		listing = {}
		local pipe = io.popen("ls -A " .. Raster.Quote(dir) .. " 2>/dev/null")
		for name in pipe:lines() do listing[name:lower()] = listing[name:lower()] or name end
		pipe:close()
		listings[dir] = listing
	end
	return listing
end

-- The path under dir that names the parts, each matched without case.
local function Find(dir, parts)
	for _, part in ipairs(parts) do
		local name = Listing(dir)[part:lower()]
		if not name then return nil end
		dir = dir .. "/" .. name
	end
	return dir
end

-- The working directory's own name. Text layout resolves a font on every
-- measurement, and Lua cannot change directory: ask for it once.
local workingDirName
local function WorkingDirName()
	if workingDirName == nil then
		local pipe = io.popen("pwd")
		local dir = pipe:read("*l")
		pipe:close()
		workingDirName = dir and dir:match("([^/]+)$") or ""
	end
	return workingDirName
end

-- Remembers the folder of a loaded addon (the folder of its TOC).
function AddonFiles.Register(name, dir)
	if type(name) == "string" and type(dir) == "string" then AddonFiles.dirs[name:lower()] = dir end
end

function AddonFiles.Resolve(path)
	if type(path) ~= "string" then return nil end
	local addon, rest = path:gsub("\\", "/"):match("^[Ii][Nn][Tt][Ee][Rr][Ff][Aa][Cc][Ee]/[Aa][Dd][Dd][Oo][Nn][Ss]/([^/]+)/(.+)$")
	if not addon then return nil end
	local parts = {}
	for part in rest:gmatch("[^/]+") do parts[#parts + 1] = part end
	local candidates = {}
	if AddonFiles.dirs[addon:lower()] then candidates[1] = AddonFiles.dirs[addon:lower()] end
	for _, root in ipairs(AddonFiles.roots) do
		local dir = Find(root, { addon })
		if dir then candidates[#candidates + 1] = dir end
	end
	if WorkingDirName():lower() == addon:lower() then candidates[#candidates + 1] = "." end
	-- The client loads a file named without an extension from its .blp, else its .tga.
	local names = { parts[#parts] }
	if not names[1]:find(".", 1, true) then names[2], names[3] = names[1] .. ".blp", names[1] .. ".tga" end
	for _, name in ipairs(names) do
		parts[#parts] = name
		for _, dir in ipairs(candidates) do
			local file = Find(dir, parts)
			if file then return file end
		end
	end
	return nil
end

return AddonFiles
