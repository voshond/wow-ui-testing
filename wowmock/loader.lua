--[[
Loads an addon into the mock the way the client does: every file its TOC
lists, in order, with (addonName, ns) as the chunk varargs. XML files run
through wowmock.xml: their scripts and includes load in document order, and
their frames and templates are built on the mock.

Files are read and compiled once per process. Calling a compiled chunk again
runs its main body afresh (new locals and closures), so every load still
starts from a clean state.
]]
local Mock = require("wowmock")
local Xml = require("wowmock.xml")

local Loader = { skip = {} }

local chunks, documents, tocs = {}, {}, {}

-- Path fragments never loaded (libraries replaced by stand-ins in specs).
function Loader.Skip(patterns)
	Loader.skip = patterns or {}
end

local function Skipped(path)
	for _, pattern in ipairs(Loader.skip) do
		if path:find(pattern, 1, true) then return true end
	end
	return false
end

local BOM = "\239\187\191"

-- Like the client, a leading UTF-8 byte order mark is skipped.
local function Compile(path)
	local chunk = chunks[path]
	if not chunk then
		local handle = assert(io.open(path, "rb"))
		local source = handle:read("*a")
		handle:close()
		if source:sub(1, 3) == BOM then source = source:sub(4) end
		chunk = assert(loadstring(source, "@" .. path))
		chunks[path] = chunk
	end
	return chunk
end

-- Parsed once per process; the parser drops comments like the client
-- (Ace3's AceConfig-3.0.xml has a commented-out include).
local function XmlDocument(path)
	local document = documents[path]
	if not document then
		local handle = assert(io.open(path, "rb"))
		local text = handle:read("*a")
		handle:close()
		if text:sub(1, 3) == BOM then text = text:sub(4) end
		document = Xml.Parse(text, path)
		documents[path] = document
	end
	return document
end

function Loader.TocFiles(tocPath)
	local files = tocs[tocPath]
	if not files then
		local dir = tocPath:match("^(.*)/[^/]+$")
		files = {}
		for line in io.lines(tocPath) do
			line = line:gsub("\r", ""):gsub("^%s+", ""):gsub("%s+$", "")
			if line ~= "" and not line:match("^#") then
				files[#files + 1] = dir .. "/" .. line:gsub("\\", "/")
			end
		end
		tocs[tocPath] = files
	end
	return files
end

-- The client's file modules: what a Lua file returns is its module, named
-- by the addon and the file's path in it ("Blizzard_Foo.Shared.Util" for
-- Blizzard_Foo/Shared/Util.lua). import(name) returns one; a name that starts
-- with "." is in the addon whose file imports it.
local importing = {}

local function ModuleName(path, addonName)
	local file = path:match("/" .. addonName:gsub("%p", "%%%0") .. "/(.-)%.lua$")
	return file and addonName .. "." .. file:gsub("/", ".")
end

function Loader.Import(name)
	if name:sub(1, 1) == "." then name = (importing[#importing] or "") .. name end
	local module = Mock.modules[name]
	if module == nil then error("import: no module " .. name .. " was loaded", 2) end
	return module
end

local function LoadFile(path, addonName, ns)
	if Skipped(path) then return end
	if path:match("%.xml$") then
		Xml.Load(XmlDocument(path), path, function(file) LoadFile(file, addonName, ns) end)
	elseif path:match("%.lua$") then
		importing[#importing + 1] = addonName
		local ok, module = pcall(Compile(path), addonName, ns)
		importing[#importing] = nil
		if not ok then error(module, 0) end
		local name = module ~= nil and ModuleName(path, addonName)
		if name then Mock.modules[name] = module end
	else
		error("wowmock can't load " .. path)
	end
end
Loader.LoadFile = LoadFile

-- Addon file paths (Interface\AddOns\<addon>\...) resolve to the TOC's folder,
-- so the text measurer finds fonts the addon ships.
local ok, AddonFiles = pcall(require, "wowproof.sources.addon_files")

function Loader.LoadToc(tocPath, addonName, ns)
	ns = ns or {}
	local dir = tocPath:match("^(.*)/[^/]+$") or "."
	if ok then AddonFiles.Register(addonName, dir) end
	-- Its files on the Lua stack blame it for blocked calls (Mock.blockedCalls).
	Mock.addonDirs[#Mock.addonDirs + 1] = { name = addonName, dir = dir }
	for _, file in ipairs(Loader.TocFiles(tocPath)) do LoadFile(file, addonName, ns) end
	-- Like the client, the addon folder's Bindings.xml loads after its files.
	local bindings = dir .. "/Bindings.xml"
	local handle = io.open(bindings)
	if handle then
		handle:close()
		Mock.LoadBindings(XmlDocument(bindings), bindings)
	end
	Mock.loadedAddons[addonName] = true
	return ns
end

-- Third-party addons fetched by scripts/fetch-wut.sh, and the flavour TOC
-- suffixes the client prefers over a plain Name.toc.
Loader.addonsDir = ".wut/addons"
Loader.tocSuffixes = { "_Vanilla", "-Vanilla", "_Classic", "-Classic" }

local function Exists(path)
	local handle = io.open(path)
	if handle then handle:close() end
	return handle ~= nil
end

local function FirstLine(path)
	local handle = io.open(path)
	if not handle then return nil end
	local line = handle:read("*l")
	handle:close()
	return line and line:match("^%s*(.-)%s*$")
end

-- The TOC the client would load for `base` ("Dir/Name.toc").
function Loader.ResolveToc(base)
	local stem = base:gsub("%.toc$", "")
	for _, suffix in ipairs(Loader.tocSuffixes) do
		if Exists(stem .. suffix .. ".toc") then return stem .. suffix .. ".toc" end
	end
	if Exists(base) then return base end
	error("no TOC for " .. base, 2)
end

-- Loads a fetched third-party addon by its wut.config.lua name, through the
-- TOC its config entry names (or <name>.toc). The addon name passed to its
-- files is the TOC's folder, like the client's. Returns ns and that name.
function Loader.LoadAddon(name, ns)
	local dir = Loader.addonsDir .. "/" .. name
	local toc = Loader.ResolveToc(dir .. "/" .. (FirstLine(dir .. "/.wut-toc") or name .. ".toc"))
	local addonName = toc:match("([^/]+)/[^/]+$")
	return Loader.LoadToc(toc, addonName, ns), addonName
end

return Loader
