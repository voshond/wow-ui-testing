--[[
Renders named proof scenarios of the addon in the current directory, as its
wut.config.lua `proof` section describes them. See USAGE below and the
README, "Rendering for agents".
]]
local SCRIPT = arg[0]
local LIB_ROOT = SCRIPT:match("^(.*)/wowproof/cli%.lua$") or "."
package.path = LIB_ROOT .. "/?.lua;" .. LIB_ROOT .. "/?/init.lua;" .. package.path

local Config = require("wowtest.config")
local Runner = require("wowproof.runner")

-- The mock replaces print with its chat log once a setup installs it.
local function Print(line) io.write(line, "\n") end

local USAGE = [[
Usage: luajit .wut/wowproof/cli.lua [options] [scenario...]

  scenario              a scenario's exact name, or text its name contains;
                        none renders every scenario and the contact sheet
  --list                print the scenario names and exit
  --tree                also write <name>.tree.txt: the frame tree with
                        resolved rects, anchors and size mismatches
  --debug               draw red borders around regions and green dots on
                        their anchor points
  --at SECONDS          advance the mock clock SECONDS after the build, before
                        the render (timers and OnUpdate run)
  --out DIR             write the files to DIR instead of the proof's folder
  --config FILE         host config (default: the first of DEFAULTS)

Prints one line per render with its PNG (or SVG), the tree file, and the
widget calls the mock recorded but does not implement. Exits 1 when a
scenario fails, 2 on a usage or config error.]]
USAGE = USAGE:gsub("DEFAULTS", table.concat(Config.DEFAULT_FILES, ", "))

local function Fail(message)
	io.stderr:write(message, "\n")
	os.exit(2)
end

local function ParseArgs(list)
	local options = { names = {} }
	local i = 1
	local function Value(option)
		i = i + 1
		return list[i] or Fail(option .. " needs a value\n\n" .. USAGE)
	end
	while list[i] do
		local value = list[i]
		if value == "-h" or value == "--help" then
			options.help = true
		elseif value == "--list" then
			options.list = true
		elseif value == "--tree" then
			options.tree = true
		elseif value == "--debug" then
			options.debug = true
		elseif value == "--at" then
			local text = Value(value)
			options.at = tonumber(text)
			if not options.at or options.at < 0 then Fail("--at needs a number of seconds, not " .. text) end
		elseif value == "--out" then
			options.out = Value(value)
		elseif value == "--config" then
			options.config = Value(value)
		elseif value:sub(1, 1) == "-" then
			Fail("unknown option " .. value .. "\n\n" .. USAGE)
		else
			options.names[#options.names + 1] = value
		end
		i = i + 1
	end
	return options
end

local function Exists(file)
	local handle = io.open(file)
	if handle then handle:close() end
	return handle ~= nil
end

-- A setup returns the proof, a function that builds it, or a table with a
-- Proof() function (the usual setup module).
local function ProofFrom(value, file)
	if type(value) == "function" then value = value() end
	if type(value) == "table" and type(value.Proof) == "function" then value = value.Proof() end
	if type(value) ~= "table" or type(value.Snapshot) ~= "function" then
		Fail(file .. " must return a wowproof instance, a function that builds one, or a table with Proof()")
	end
	return value
end

-- Per name: the scenario with exactly that name, else every scenario whose
-- name contains it. Keeps the scenarios' order.
local function Select(scenarios, names)
	if #names == 0 then return scenarios end
	local chosen, unmatched = {}, {}
	for _, name in ipairs(names) do
		local exact, partial = nil, {}
		for _, scenario in ipairs(scenarios) do
			if scenario.name == name then exact = scenario end
			if scenario.name:find(name, 1, true) then partial[#partial + 1] = scenario end
		end
		local matches = exact and { exact } or partial
		if #matches == 0 then unmatched[#unmatched + 1] = name end
		for _, scenario in ipairs(matches) do chosen[scenario] = true end
	end
	if #unmatched > 0 then
		local known = {}
		for index, scenario in ipairs(scenarios) do known[index] = "  " .. scenario.name end
		Fail("no scenario matches " .. table.concat(unmatched, ", ") .. "; the scenarios are:\n" .. table.concat(known, "\n"))
	end
	local selected = {}
	for _, scenario in ipairs(scenarios) do
		if chosen[scenario] then selected[#selected + 1] = scenario end
	end
	return selected
end

local options = ParseArgs(arg)
if options.help then
	Print(USAGE)
	os.exit(0)
end

local found, configFile = pcall(Config.Find, options.config, Exists)
if not found then Fail(configFile) end
local loaded, config = pcall(Config.LoadProof, configFile)
if not loaded then Fail(config) end

local hostPath = {}
for _, entry in ipairs(config.path) do hostPath[#hostPath + 1] = entry .. ";" end
package.path = table.concat(hostPath) .. "./?.lua;./?/init.lua;" .. package.path

local proof = ProofFrom(dofile(config.proof.setup), config.proof.setup)
if options.out then proof.outDir = options.out end

local scenarios = {}
for _, file in ipairs(config.proof.scenarios) do
	local list = dofile(file)
	if type(list) ~= "table" then Fail(file .. " must return a list of { name, build, options } scenarios") end
	for _, scenario in ipairs(list) do scenarios[#scenarios + 1] = scenario end
end

if options.list then
	for _, scenario in ipairs(scenarios) do Print(scenario.name) end
	os.exit(0)
end

local prepare
if options.at then
	local Mock = package.loaded["wowmock"]
	if type(Mock) ~= "table" or not Mock.Advance then Fail("--at needs the setup to load wowmock (Mock.Advance)") end
	prepare = function() Mock.Advance(options.at) end
end

local _, failed = Runner.Run({
	proof = proof,
	scenarios = Select(scenarios, options.names),
	overrides = { debug = options.debug or nil, tree = options.tree or nil },
	prepare = prepare,
	sheet = #options.names == 0,
	print = Print,
})
os.exit(failed == 0 and 0 or 1, true)
