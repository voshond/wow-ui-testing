--[[
Loads the addon in the current directory on the mocked client, as its
wut.config.lua `driver` section (or a proof scenario) describes, and runs a
driver script on it. See USAGE below and the README, "Driving an addon".
]]
local SCRIPT = arg[0]
local LIB_ROOT = SCRIPT:match("^(.*)/wowmock/cli%.lua$") or "."
package.path = LIB_ROOT .. "/?.lua;" .. LIB_ROOT .. "/?/init.lua;" .. package.path

local Config = require("wowtest.config")
local Driver = require("wowmock.driver")

-- The mock replaces print with its chat log once a setup installs it.
local function Print(line) io.write(line, "\n") end

local USAGE = [[
Usage: luajit .wut/wowmock/cli.lua --run 'STEP; STEP; ...' [options]

  --run SCRIPT          the steps, apart by ";" or a new line
  --scenario NAME       start from the proof scenario with that name instead
                        of the driver setup; its frame is the default FRAME
  --config FILE         host config (default: the first of DEFAULTS)

Steps:
STEPS

Prints one line per step with its result, the chat it printed, and a
summary. Exits 1 when a step fails or the addon handed an error to
geterrorhandler(), 2 on a usage or config error.]]
USAGE = USAGE:gsub("DEFAULTS", table.concat(Config.DEFAULT_FILES, ", ")):gsub("STEPS", Driver.STEPS)

local function Fail(message)
	io.stderr:write(message, "\n")
	os.exit(2)
end

local function ParseArgs(list)
	local options = {}
	local i = 1
	local function Value(option)
		i = i + 1
		return list[i] or Fail(option .. " needs a value\n\n" .. USAGE)
	end
	while list[i] do
		local value = list[i]
		if value == "-h" or value == "--help" then
			options.help = true
		elseif value == "--run" then
			options.script = Value(value)
		elseif value == "--scenario" then
			options.scenario = Value(value)
		elseif value == "--config" then
			options.config = Value(value)
		else
			Fail("unknown argument " .. value .. "\n\n" .. USAGE)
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

local options = ParseArgs(arg)
if options.help then
	Print(USAGE)
	os.exit(0)
end
if not options.script then Fail("--run needs a script\n\n" .. USAGE) end

local found, configFile = pcall(Config.Find, options.config, Exists)
if not found then Fail(configFile) end
local loaded, config = pcall(Config.LoadDriver, configFile)
if not loaded then Fail(config) end
if options.scenario and not config.proof then Fail("--scenario needs a proof section in " .. configFile) end
if not options.scenario and not config.driver then
	Fail(configFile .. " has no driver section and no --scenario was given (see the README, Driving an addon)")
end

local hostPath = {}
for _, entry in ipairs(config.path) do hostPath[#hostPath + 1] = entry .. ";" end
package.path = table.concat(hostPath) .. "./?.lua;./?/init.lua;" .. package.path

local proofFile = config.proof and config.proof.setup
local LoadProof = proofFile and function() return require("wowproof.runner").LoadProof(proofFile) end

local scenario
if options.scenario then
	local scenariosLoaded, scenarios = pcall(require("wowproof.runner").LoadScenarios, config.proof.scenarios)
	if not scenariosLoaded then Fail(scenarios) end
	local names = {}
	for index, entry in ipairs(scenarios) do
		if entry.name == options.scenario then scenario = entry end
		names[index] = "  " .. entry.name
	end
	if not scenario then Fail("no scenario is named " .. options.scenario .. "; the scenarios are:\n" .. table.concat(names, "\n")) end
end

-- The driver setup returns a function that loads the addon and returns its
-- ns and, optionally, the frame tree and render use by default.
local booted, ns, frame = xpcall(function()
	if config.setup then dofile(config.setup) end
	if scenario then return nil, scenario.build() end
	local boot = dofile(config.driver.setup)
	if type(boot) ~= "function" then error(config.driver.setup .. " must return a function that loads the addon", 0) end
	return boot()
end, debug.traceback)
if not booted then
	Print("  FAIL setup\n    " .. tostring(ns):gsub("\n", "\n    "))
	os.exit(1)
end

local _, failed, errors = Driver.Run({ script = options.script, ns = ns, frame = frame, Proof = LoadProof, print = Print })
os.exit((failed == 0 and #errors == 0) and 0 or 1, true)
