local Tree = require("wowproof.tree")

local Runner = {}

local function Selected(name, filters)
	if not filters or #filters == 0 then return true end
	for _, filter in ipairs(filters) do
		if name:find(filter, 1, true) then return true end
	end
	return false
end

local function Merge(base, overrides)
	if not overrides then return base end
	local merged = {}
	for key, value in pairs(base or {}) do merged[key] = value end
	for key, value in pairs(overrides) do merged[key] = value end
	return merged
end

-- options: proof, scenarios ({ name, build, options }), filters, print,
-- after(scenario), and for one-off renders: overrides (merged over each
-- scenario's snapshot options), prepare(region, scenario) (runs between the
-- build and the snapshot) and sheet = false (no contact sheet).
function Runner.Run(options)
	local proof, print = options.proof, options.print or print
	local passed, failed = 0, 0
	for _, scenario in ipairs(options.scenarios) do
		if Selected(scenario.name, options.filters) then
			local ok, err = xpcall(function()
				local region = scenario.build()
				if options.prepare then options.prepare(region, scenario) end
				local entry = proof:Snapshot(region, scenario.name, Merge(scenario.options, options.overrides))
				print(string.format("  ok   %-40s %s", scenario.name, entry.png or entry.svg))
				if entry.tree then print(string.format("       tree %s", entry.tree)) end
				if entry.gaps and #entry.gaps > 0 then
					local calls = 0
					for _, gap in ipairs(entry.gaps) do calls = calls + gap.count end
					print(string.format("       %d calls the mock did not implement: %s", calls, Tree.FormatCounts(entry.gaps)))
				end
			end, debug.traceback)
			if ok then
				passed = passed + 1
			else
				failed = failed + 1
				proof:Fail(scenario.name, err)
				print(string.format("  FAIL %s\n    %s", scenario.name, tostring(err):gsub("\n", "\n    ")))
			end
			if options.after then options.after(scenario) end
		end
	end
	if options.sheet == false then
		print(string.format("%d snapshots, %d failed", passed, failed))
		return passed, failed
	end
	local sheet = proof:Sheet()
	print(string.format("%d snapshots, %d failed: %s", passed, failed, sheet))
	return passed, failed, sheet
end

return Runner
