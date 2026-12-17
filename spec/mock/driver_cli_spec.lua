local Config = require("wowtest.config")
local Driver = require("wowmock.driver")
local Raster = require("wowproof.raster")

local CONFIG = "spec/fixtures/driver/wut.config.lua"

local function Run(script, extra, config)
	local command = Config.Quote(arg[-1] or "luajit") .. " wowmock/cli.lua --config " .. (config or CONFIG)
		.. (script and " --run " .. Config.Quote(script) or "") .. " " .. (extra or "") .. " 2>&1; echo \"exit=$?\""
	local handle = io.popen(command)
	local output = handle:read("*a")
	handle:close()
	return output, tonumber(output:match("exit=(%d+)%s*$"))
end

local function Has(output, text)
	return output:find(text, 1, true) ~= nil
end

describe("wowmock driver", function()
	it("splits steps at ; and new lines, and gives a lua step the rest", function()
		assert.same({ "event A 1", "advance 2", "lua local x = 1; return x\nend" },
			Driver.Split(" event A 1 ;; advance 2  \n lua local x = 1; return x\nend\n"))
		assert.same({ "tree", "lua" }, Driver.Split("tree; lua"))
	end)

	it("splits words at spaces and keeps quoted text together", function()
		local words, quoted = Driver.Words('event CHAT_MSG_SAY "hello there" 3')
		assert.same({ "event", "CHAT_MSG_SAY", "hello there", "3" }, words)
		assert.same({ [3] = true }, quoted)
	end)
end)

describe("wowmock driver cli", function()
	local dir

	before_each(function()
		dir = io.popen("mktemp -d"):read("*l")
	end)

	after_each(function()
		os.execute("rm -rf " .. Config.Quote(dir))
	end)

	it("drives the addon from the config's driver setup and prints each step's result", function()
		local output, code = Run("event PLAYER_ENTERING_WORLD true false; advance 2; click DriverAddonPanel.Button; "
			.. "slash /driver on; tree DriverAddonPanel; errors; render " .. dir .. "/out.png; "
			.. "lua return ns.isLogin, ns.clicks, DriverAddonPanel.Label:GetText()")
		assert.equals(0, code, output)
		assert.is_true(Has(output, "  ok   event PLAYER_ENTERING_WORLD true false 1 frame listens\n"), output)
		assert.is_true(Has(output, "  ok   advance 2                            GetTime() 102.0\n"), output)
		assert.is_true(Has(output, "DriverAddonPanel.Button took the click\n"), output)
		assert.is_true(Has(output, "SlashCmdList.DRIVERADDON\n       chat: Driver Addon: on\n"), output)
		assert.is_true(Has(output, "       Frame DriverAddonPanel  x=10 y=20 w=160 h=60  MEDIUM level=1  shown\n"), output)
		assert.is_true(Has(output, "         Button .Button  x=70 y=52 w=40 h=20  MEDIUM level=2  shown\n"), output)
		assert.is_true(Has(output, "  ok   errors                               0 errors\n"), output)
		assert.is_true(Has(output, dir .. "/out.png\n"), output)
		assert.is_true(Has(output, "true 1 clicked 1\n"), output)
		assert.is_true(Has(output, "8 steps, 0 failed, 0 errors\n"), output)
		assert.is_true(Raster.Exists(dir .. "/out.png"))
	end)

	it("goes on after a failing step and exits 1", function()
		local output, code = Run("slash /driver boom; click Nope; advance soon; bogus; lua return 1 + 1")
		assert.equals(1, code, output)
		assert.is_true(Has(output, "  FAIL slash /driver boom\n    spec/fixtures/addon/DriverAddon/DriverAddon.lua:"), output)
		assert.is_true(Has(output, "  FAIL click Nope\n    no frame Nope\n"), output)
		assert.is_true(Has(output, "advance's seconds must be a number, not soon"), output)
		assert.is_true(Has(output, "unknown step bogus; the steps are event, advance, click"), output)
		assert.is_true(Has(output, "  ok   lua return 1 + 1"), output)
		assert.is_true(Has(output, "5 steps, 4 failed, 4 errors\n"), output)
	end)

	it("collects the errors the addon hands to geterrorhandler and exits 1", function()
		local output, code = Run("slash /driver report; errors")
		assert.equals(1, code, output)
		assert.is_true(Has(output, "  ok   slash /driver report"), output)
		assert.is_true(Has(output, "  ok   errors                               1 error\n       Driver Addon: reported\n"), output)
		assert.is_true(Has(output, "2 steps, 0 failed, 1 errors\n"), output)
	end)

	it("starts from a proof scenario whose frame tree and render use by default", function()
		local output, code = Run("advance 3; tree; render " .. dir .. "/panel.png", "--scenario panel")
		assert.equals(0, code, output)
		assert.is_true(Has(output, "Frame FixturePanel  x=10 y=20 w=200 h=60"), output)
		assert.is_true(Has(output, "3 calls the mock did not implement: SetClampedToScreen x2, SetToplevel"), output)
		assert.is_true(Raster.Exists(dir .. "/panel.png"))
	end)

	it("gives tree the frame the driver setup returned, or the one it names", function()
		local output, code = Run("tree; tree DriverAddonPanel.Button")
		assert.equals(0, code, output)
		assert.is_true(Has(output, "  ok   tree                                 8 lines\n       Frame DriverAddonPanel "), output)
		assert.is_true(Has(output, "  ok   tree DriverAddonPanel.Button         2 lines\n       Button .Button "), output)
	end)

	it("rejects a missing script, unknown arguments, scenarios and configs without a driver section", function()
		local output, code = Run(nil)
		assert.equals(2, code, output)
		assert.is_true(Has(output, "--run needs a script"), output)
		assert.equals(2, select(2, Run("errors", "--bogus")))
		local scenario, scenarioCode = Run("errors", "--scenario nothing")
		assert.equals(2, scenarioCode, scenario)
		assert.is_true(Has(scenario, "no scenario is named nothing; the scenarios are:\n  panel\n"), scenario)
		local missing, missingCode = Run("errors", nil, "spec/fixtures/proof/wut.config.lua")
		assert.equals(2, missingCode, missing)
		assert.is_true(Has(missing, "has no driver section and no --scenario was given"), missing)
	end)
end)
