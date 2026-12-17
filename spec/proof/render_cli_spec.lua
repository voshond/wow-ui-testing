local Config = require("wowtest.config")
local Raster = require("wowproof.raster")

local CONFIG = "spec/fixtures/proof/wut.config.lua"

local function Run(args, config, env)
	local command = (env or "WOWPROOF_BACKEND=quads ") .. Config.Quote(arg[-1] or "luajit") .. " wowproof/cli.lua --config " .. (config or CONFIG)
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
		assert.is_true(Raster.Exists(dir .. "/panel.png"))
		assert.is_true(Raster.Exists(dir .. "/panel.quads.txt"))
		assert.is_false(Raster.Exists(dir .. "/index.html"))
	end)

	it("renders every scenario matching a text, or all with a contact sheet", function()
		assert.is_true(Has(Run("pan --out " .. dir), "2 snapshots, 0 failed\n"))
		local output, code = Run("--out " .. dir)
		assert.equals(0, code, output)
		assert.is_true(Has(output, "4 snapshots, 0 failed: " .. dir .. "/index.html"), output)
	end)

	it("writes the frame tree with --tree and the overlay with --debug", function()
		local output, code = Run("panel --tree --debug --at 3 --out " .. dir)
		assert.equals(0, code, output)
		assert.is_true(Has(output, "tree " .. dir .. "/panel.tree.txt"), output)
		local tree = Raster.Read(dir .. "/panel.tree.txt")
		assert.is_true(Has(tree, "Frame FixturePanel  x=10 y=20 w=200 h=60  MEDIUM level=1  shown"), tree)
		assert.is_true(Has(tree, "Texture .Background"), tree)
		assert.is_true(Has(tree, "! size 50x50 stored, 200x60 from the anchors"), tree)
		local quads = Raster.Read(dir .. "/panel.quads.txt")
		assert.is_true(Has(quads, "pos=10,20,10,20.5,210,20,210,20.5 uv=0,0,0,1,1,0,1,1 colors=1,0,0,0.8/"), quads)
		assert.is_true(Has(quads, "pos=8.5,18.5,8.5,21.5,11.5,18.5,11.5,21.5 uv=0,0,0,1,1,0,1,1 colors=0,1,0,1/"), quads)
		assert.is_true(Has(quads, "pos=20,28,20,44,182,28,182,44"), quads)
	end)

	it("fails with one clear error when WOWPROOF_BACKEND selects the removed svg backend", function()
		local output, code = Run("panel --out " .. dir, nil, "WOWPROOF_BACKEND=svg ")
		assert.is_true(code ~= 0, output)
		assert.is_true(Has(output, "the svg backend is gone since v0.4.0 (v0.3.10 was the last release with it)"), output)
		assert.is_false(Raster.Exists(dir .. "/panel.png"), output)
	end)

	it("advances the mock clock with --at before the render", function()
		local function Glyphs(quads) return select(2, quads:gsub("image=glyph", "")) end
		Run("panel --out " .. dir)
		local start = Raster.Read(dir .. "/panel.quads.txt")
		assert.is_true(Has(start, "pos=20,28,20,44,38,28,38,44 "), start)
		Run("panel --at 3 --out " .. dir)
		local later = Raster.Read(dir .. "/panel.quads.txt")
		assert.is_true(Has(later, "pos=20,28,20,44,182,28,182,44 "), later)
		assert.equals(3, Glyphs(later), later)
		assert.is_true(Glyphs(start) < Glyphs(later), start)
	end)

	it("draws animations at the time --at asks for", function()
		Run("pulse --at 0.5 --out " .. dir)
		local half = Raster.Read(dir .. "/pulse.quads.txt")
		assert.is_true(Has(half, "pos=25,25,25,75,75,25,75,75 uv=0,0,0,1,1,0,1,1 colors=1,0.5,0,0.6/"), half)
		Run("pulse --at 1 --out " .. dir)
		local peak = Raster.Read(dir .. "/pulse.quads.txt")
		assert.is_true(Has(peak, "pos=20,20,20,80,80,20,80,80 uv=0,0,0,1,1,0,1,1 colors=1,0.5,0,1/"), peak)
	end)

	it("draws a native aura container's icons with swipes that --at moves", function()
		-- Swipe triangles have three corners; rectangles have four.
		local function Triangles(quads)
			local count = 0
			for pos in quads:gmatch("pos=([%d.,-]+)") do
				if select(2, pos:gsub(",", "")) == 5 then count = count + 1 end
			end
			return count
		end
		local output, code = Run("auras --tree --at 1 --out " .. dir)
		assert.equals(0, code, output)
		local tree = Raster.Read(dir .. "/auras.tree.txt")
		assert.is_true(Has(tree, "anchor TOPLEFT to FixtureAuras TOPLEFT 72,0"), tree)
		assert.is_true(Has(tree, "AuraContainer FixtureAuras  x=20 y=20 w=104 h=32"), tree)
		local early = Triangles(Raster.Read(dir .. "/auras.quads.txt"))
		Run("auras --at 3 --out " .. dir)
		local late = Triangles(Raster.Read(dir .. "/auras.quads.txt"))
		assert.is_true(late > 0 and late < early, early .. " then " .. late)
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
