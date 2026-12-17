local Config = {}

Config.DEFAULT_FILES = { "wut.config.lua", "tests/wut.config.lua" }

local function Quote(text)
	return "'" .. text:gsub("'", "'\\''") .. "'"
end

local function WithSlash(dir)
	return dir:sub(-1) == "/" and dir or dir .. "/"
end

local function List(value, field)
	if value == nil then return {} end
	if type(value) == "string" then return { value } end
	if type(value) ~= "table" then error("config." .. field .. " must be a string or a list", 0) end
	return value
end

local SHA = "^" .. ("%x"):rep(40) .. "$"
local SHA256 = "^" .. ("[0-9a-f]"):rep(64) .. "$"

-- A git pin: { name, source = "owner/repo" or an absolute path, ref = commit SHA }.
local function GitAddon(entry, label)
	local remote = type(entry.source) == "string" and entry.source:match("^[%w_%-%.]+/[%w_%-%.]+$")
	local localRepo = type(entry.source) == "string" and entry.source:sub(1, 1) == "/"
	if not remote and not localRepo then error(label .. " source must be owner/repo or an absolute path", 0) end
	if type(entry.ref) ~= "string" or not entry.ref:match(SHA) then
		error(label .. " ref must be a full commit SHA", 0)
	end
	return { name = entry.name, source = entry.source, ref = entry.ref, toc = entry.toc }
end

-- A release zip pin: { name, url = "https://..." (or file:// for a local
-- mirror), sha256 = the zip's lowercase hex digest }.
local function ReleaseAddon(entry, label)
	if type(entry.url) ~= "string" or not (entry.url:match("^https://") or entry.url:match("^file:///")) then
		error(label .. " url must be an https:// (or file:///) URL", 0)
	end
	if type(entry.sha256) ~= "string" or not entry.sha256:match(SHA256) then
		error(label .. " sha256 must be 64 lowercase hex digits", 0)
	end
	return { name = entry.name, url = entry.url, sha256 = entry.sha256, toc = entry.toc }
end

function Config.NormalizeAddons(raw)
	local addons, seen = {}, {}
	for index, entry in ipairs(List(raw, "addons")) do
		local label = "config.addons[" .. index .. "]"
		if type(entry) ~= "table" then error(label .. " must be a table", 0) end
		if type(entry.name) ~= "string" or not entry.name:match("^[%w_%-%.]+$") then
			error(label .. " needs a folder-safe name", 0)
		end
		if seen[entry.name] then error(label .. " repeats the name " .. entry.name, 0) end
		if entry.toc ~= nil and (type(entry.toc) ~= "string" or not entry.toc:match("%.toc$") or entry.toc:find("%.%.")) then
			error(label .. " toc must be a .toc path inside the addon", 0)
		end
		if entry.url ~= nil and entry.source ~= nil then
			error(label .. " pins either a git source or a release url, not both", 0)
		end
		seen[entry.name] = true
		addons[#addons + 1] = entry.url ~= nil and ReleaseAddon(entry, label) or GitAddon(entry, label)
	end
	return addons
end

-- The proof section the render CLI (wowproof/cli.lua) reads: setup, a file
-- that returns the wowproof instance (or a function, or a table with a
-- Proof() function, that builds it), and the scenario files, each returning
-- a list of { name, build, options }.
function Config.NormalizeProof(raw)
	if raw == nil then return nil end
	if type(raw) ~= "table" then error("config.proof must be a table", 0) end
	if type(raw.setup) ~= "string" then error("config.proof.setup must name the file that builds the proof", 0) end
	local scenarios = List(raw.scenarios, "proof.scenarios")
	if #scenarios == 0 then error("config.proof.scenarios names no scenario file", 0) end
	return { setup = raw.setup, scenarios = scenarios }
end

-- The driver section the driver CLI (wowmock/cli.lua) reads: setup, a file
-- that returns a function that installs the mock and loads the addon.
function Config.NormalizeDriver(raw)
	if raw == nil then return nil end
	if type(raw) ~= "table" then error("config.driver must be a table", 0) end
	if type(raw.setup) ~= "string" then error("config.driver.setup must name the file that loads the addon", 0) end
	return { setup = raw.setup }
end

-- The lint section wowtest --lint reads: the Lua files to check (include
-- and exclude, as for syntax), the addon's own globals and the allowed
-- ones (names or "*" patterns), and client data tables (scripts/
-- global_tables.py --scan) whose strings the addon reads.
function Config.NormalizeLint(raw)
	if raw == nil then return nil end
	if type(raw) ~= "table" then error("config.lint must be a table", 0) end
	local lint = {
		include = List(raw.include, "lint.include"),
		exclude = List(raw.exclude, "lint.exclude"),
		globals = List(raw.globals, "lint.globals"),
		allow = List(raw.allow, "lint.allow"),
		clientdata = List(raw.clientdata, "lint.clientdata"),
	}
	if #lint.include == 0 then error("config.lint.include names no file or folder to lint", 0) end
	return lint
end

function Config.Normalize(raw)
	if type(raw) ~= "table" then error("config must return a table", 0) end
	local specs = {}
	for index, entry in ipairs(List(raw.specs, "specs")) do
		if type(entry) == "string" then entry = { dir = entry } end
		if type(entry.dir) ~= "string" then error("config.specs[" .. index .. "] needs a dir", 0) end
		specs[#specs + 1] = { dir = WithSlash(entry.dir), prefix = entry.prefix and WithSlash(entry.prefix) or "" }
	end
	if #specs == 0 then error("config.specs names no spec dir", 0) end
	local syntax = raw.syntax or {}
	return {
		specs = specs,
		addons = Config.NormalizeAddons(raw.addons),
		pattern = raw.pattern or "*_spec.lua",
		path = List(raw.path, "path"),
		setup = raw.setup,
		proof = Config.NormalizeProof(raw.proof),
		driver = Config.NormalizeDriver(raw.driver),
		lint = Config.NormalizeLint(raw.lint),
		syntax = { include = List(syntax.include, "syntax.include"), exclude = List(syntax.exclude, "syntax.exclude") },
	}
end

function Config.Find(explicit, exists)
	if explicit then return explicit end
	for _, file in ipairs(Config.DEFAULT_FILES) do
		if exists(file) then return file end
	end
	error("no config found (tried " .. table.concat(Config.DEFAULT_FILES, ", ") .. "); pass --config FILE", 0)
end

local function LoadRaw(file)
	local chunk, err = loadfile(file)
	if not chunk then error("cannot load config " .. err, 0) end
	return chunk()
end

function Config.Load(file)
	return Config.Normalize(LoadRaw(file))
end

-- Only what the render CLI needs: a config without specs works too.
function Config.LoadProof(file)
	local raw = LoadRaw(file)
	if type(raw) ~= "table" then error("config must return a table", 0) end
	local proof = Config.NormalizeProof(raw.proof)
	if not proof then error(file .. " has no proof section (see the README, Rendering for agents)", 0) end
	return { path = List(raw.path, "path"), proof = proof }
end

-- Only what the driver CLI needs: the driver section, and the proof section
-- when there is one (for tree, render and --scenario).
function Config.LoadDriver(file)
	local raw = LoadRaw(file)
	if type(raw) ~= "table" then error("config must return a table", 0) end
	return {
		path = List(raw.path, "path"),
		setup = raw.setup,
		proof = Config.NormalizeProof(raw.proof),
		driver = Config.NormalizeDriver(raw.driver),
	}
end

function Config.SpecPath(config, key)
	for _, entry in ipairs(config.specs) do
		if entry.prefix ~= "" and key:sub(1, #entry.prefix) == entry.prefix then
			return entry.dir .. key:sub(#entry.prefix + 1)
		end
	end
	for _, entry in ipairs(config.specs) do
		if entry.prefix == "" then return entry.dir .. key end
	end
	error("no spec dir for " .. key, 0)
end

function Config.SpecKey(entry, path)
	return entry.prefix .. path:sub(#entry.dir + 1)
end

function Config.FindSpecsCommand(config, entry)
	return "find " .. Quote(entry.dir) .. " -name " .. Quote(config.pattern)
end

-- The find command for the files of { include, exclude } named `name` ('*.lua').
local function FindCommand(section, name)
	local parts = { "find" }
	for _, root in ipairs(section.include) do parts[#parts + 1] = Quote(root) end
	parts[#parts + 1] = "-name " .. Quote(name)
	for _, pattern in ipairs(section.exclude) do parts[#parts + 1] = "-not -path " .. Quote(pattern) end
	return table.concat(parts, " ")
end

function Config.SyntaxCommand(config)
	if #config.syntax.include == 0 then return nil end
	return FindCommand(config.syntax, "*.lua")
end

-- The Lua files and the TOCs (for their SavedVariables) to lint.
function Config.LintCommands(config)
	return FindCommand(config.lint, "*.lua"), FindCommand(config.lint, "*.toc")
end

Config.Quote = Quote

return Config
