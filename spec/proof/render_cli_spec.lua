local Config = require("wowtest.config")
local Raster = require("wowproof.raster")

local CONFIG = "spec/fixtures/proof/wut.config.lua"

local function Run(args, config)
	local command = Config.Quote(arg[-1] or "luajit") .. " wowproof/cli.lua --config " .. (config or CONFIG)
		.. " " .. args .. " 2>&1; echo \"exit=$?\""
	local handle = io.popen(command)
	local output = handle:read("*a")
	handle:close()
	return output, tonumber(output:match("exit=(%d+)%s*$"))
end

local function Has(output, text)
	return output:find(text, 1, true) ~= nil
end

describe("wowproof render cli", function()
	local dir

	before_each(function()
		dir = io.popen("mktemp -d"):read("*l")
	end)

	after_each(function()
		os.execute("rm -rf " .. Config.Quote(dir))
	end)

	it("lists the scenarios of the config's proof section", function()
		local output, code = Run("--list")
		assert.equals(0, code, output)
		assert.is_true(Has(output, "panel\npanel-wide\n"), output)
	end)

	it("renders one scenario by its exact name and lists the mock's gaps", function()
		local output, code = Run("panel --out " .. dir)
		assert.equals(0, code, output)
		assert.is_true(Has(output, "ok   panel "), output)
		assert.is_false(Has(output, "panel-wide"), output)
		assert.is_true(Has(output, "3 calls the mock did not implement: SetClampedToScreen x2, SetToplevel"), output)
		assert.is_true(Has(output, "1 snapshots, 0 failed\n"), output)
		assert.is_true(Raster.Exists(dir .. "/panel.svg"))
		assert.is_false(Raster.Exists(dir .. "/index.html"))
	end)

	it("renders every scenario matching a text, or all with a contact sheet", function()
		assert.is_true(Has(Run("pan --out " .. dir), "2 snapshots, 0 failed\n"))
		local output, code = Run("--out " .. dir)
		assert.equals(0, code, output)
		assert.is_true(Has(output, "2 snapshots, 0 failed: " .. dir .. "/index.html"), output)
	end)

	it("writes the frame tree with --tree and the overlay with --debug", function()
		local output = Run("panel --tree --debug --out " .. dir)
		assert.is_true(Has(output, "tree " .. dir .. "/panel.tree.txt"), output)
		local tree = Raster.Read(dir .. "/panel.tree.txt")
		assert.is_true(Has(tree, "Frame FixturePanel  x=10 y=20 w=200 h=60  MEDIUM level=1  shown"), tree)
		assert.is_true(Has(tree, "Texture .Background"), tree)
		assert.is_true(Has(tree, "! size 50x50 stored, 200x60 from the anchors"), tree)
		local svg = Raster.Read(dir .. "/panel.svg")
		assert.is_true(Has(svg, 'stroke="#ff0000"'), svg)
		assert.is_true(Has(svg, 'fill="#00ff00"'), svg)
	end)

	it("advances the mock clock with --at before the render", function()
		Run("panel --out " .. dir)
		assert.is_true(Has(Raster.Read(dir .. "/panel.svg"), 'width="18" height="16" fill="rgb(0,255,0)"'))
		Run("panel --at 3 --out " .. dir)
		local svg = Raster.Read(dir .. "/panel.svg")
		assert.is_true(Has(svg, 'width="162" height="16" fill="rgb(0,255,0)"'), svg)
		assert.is_true(Has(svg, ">3.0</tspan>"), svg)
	end)

	it("rejects unknown scenarios, options and configs without a proof section", function()
		local output, code = Run("nothing")
		assert.equals(2, code, output)
		assert.is_true(Has(output, "no scenario matches nothing; the scenarios are:\n  panel\n  panel-wide"), output)
		assert.equals(2, select(2, Run("--bogus")))
		assert.equals(2, select(2, Run("--at soon")))
		local missing, missingCode = Run("", "spec/fixtures/runner/wut.config.lua")
		assert.equals(2, missingCode, missing)
		assert.is_true(Has(missing, "has no proof section"), missing)
	end)
end)
