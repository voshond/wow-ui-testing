local Helpers = require("spec.mock.helpers")
local Mock, Loader = Helpers.Mock, Helpers.Loader

describe("wowmock loader", function()
	local ns

	before_each(function()
		ns = Helpers.LoadSample()
	end)

	it("loads the TOC's files in order through XML, skipping configured paths", function()
		assert.same({
			"spec/fixtures/addon/SampleAddon/Libs/Skipped/Skipped.lua",
			"spec/fixtures/addon/SampleAddon/SampleAddon.xml",
			"spec/fixtures/addon/SampleAddon/Events.lua",
		}, Loader.TocFiles(Helpers.TOC))
		assert.equals("SampleAddon", ns.name)
		assert.equals(1, ns.loads)
		assert.is_true(Mock.loadedAddons.SampleAddon)
	end)

	it("ignores Include and Script entries inside XML comments", function()
		local xml = "spec/fixtures/addon/SampleAddon/SampleAddon.xml"
		local handle = assert(io.open(xml))
		local text = handle:read("*a")
		handle:close()
		assert.is_not_nil(text:find('<Include file="Missing\\Missing.xml"/>', 1, true))
		assert.has_no_error(function() Loader.LoadToc(Helpers.TOC, "SampleAddon") end)
	end)

	it("passes a caller's namespace and reloads chunks afresh", function()
		local shared = { loads = 5 }
		Loader.LoadToc(Helpers.TOC, "SampleAddon", shared)
		assert.equals(6, shared.loads)
	end)

	it("fires events to registered frames", function()
		Mock.FireEvent("ADDON_LOADED", "SampleAddon")
		Mock.FireEvent("PLAYER_LOGIN")
		Mock.FireEvent("PLAYER_LOGOUT")
		assert.same({ { "ADDON_LOADED", "SampleAddon" }, { "PLAYER_LOGIN" } }, ns.events)
		assert.equals(1, SampleAddonDB.loaded)
		assert.is_true(Mock.registeredEvents.PLAYER_LOGIN)
	end)

	-- Blizzard_SharedXML's SmoothStatusBar.lua keeps a ticker of its own.
	it("holds C_Timer.After callbacks until a spec runs them", function()
		local blizzard = #Mock.timers
		Mock.FireEvent("ADDON_LOADED", "SampleAddon")
		assert.is_nil(ns.timerRan)
		assert.equals(blizzard + 1, #Mock.timers)
		Mock.RunTimers()
		assert.is_true(ns.timerRan)
		assert.equals(blizzard, #Mock.timers)
	end)

	it("runs C_Timer tickers until they are cancelled or their iterations are done", function()
		local ticks, timerRan = 0, false
		local ticker = C_Timer.NewTicker(1, function() ticks = ticks + 1 end)
		C_Timer.NewTicker(1, function() ticks = ticks + 100 end, 2)
		C_Timer.NewTimer(2, function() timerRan = true end)
		Mock.Advance(3)
		assert.equals(203, ticks)
		assert.is_true(timerRan)
		ticker:Cancel()
		assert.is_true(ticker:IsCancelled())
		Mock.Advance(2)
		assert.equals(203, ticks)
	end)

	it("advances the clock, running due timers and visible frames' OnUpdate", function()
		local fired, updates = {}, { shown = 0, hidden = 0 }
		local blizzard = #Mock.timers
		C_Timer.After(1, function() fired[#fired + 1] = GetTime() end)
		C_Timer.After(5, function() fired[#fired + 1] = "late" end)
		local shown = CreateFrame("Frame", nil, UIParent)
		shown:SetScript("OnUpdate", function(_, elapsed) updates.shown = updates.shown + elapsed end)
		local parent = CreateFrame("Frame", nil, UIParent)
		parent:Hide()
		local hidden = CreateFrame("Frame", nil, parent)
		hidden:SetScript("OnUpdate", function() updates.hidden = updates.hidden + 1 end)
		local start = GetTime()
		Mock.Advance(1.5)
		assert.equals(start + 1.5, GetTime())
		assert.same(1, #fired)
		assert.is_true(math.abs(fired[1] - (start + 1)) < 1e-9)
		assert.equals(blizzard + 1, #Mock.timers)
		assert.is_true(math.abs(updates.shown - 1.5) < 1e-9)
		assert.equals(0, updates.hidden)
	end)

	it("clears an extension's globals on every install", function()
		Mock.FireEvent("ADDON_LOADED", "SampleAddon")
		assert.is_not_nil(SampleAddonDB)
		Helpers.LoadSample()
		assert.is_nil(SampleAddonDB)
	end)
end)
