--[[
Spec file timings kept between runs: a --times run saves how long each spec
file took to .wowtest-times.lua next to the config (keep it out of git), and
a later -j run starts the slowest files first, so the last worker does not
start the longest file alone at the end.
]]
local Times = {}

-- The timings file for a config file.
function Times.Path(configFile)
	return (configFile:match("^(.*)/[^/]+$") or ".") .. "/.wowtest-times.lua"
end

-- { [spec key] = seconds }, empty without a readable file.
function Times.Load(path)
	local chunk = loadfile(path)
	local ok, times = pcall(chunk or function() end)
	return ok and type(times) == "table" and times or {}
end

-- Saves the results' seconds over the earlier timings of the same files.
function Times.Save(path, results)
	local times = Times.Load(path)
	for _, result in ipairs(results) do times[result.file] = result.seconds end
	local keys = {}
	for key in pairs(times) do keys[#keys + 1] = key end
	table.sort(keys)
	local handle = io.open(path, "w")
	if not handle then return end
	handle:write("-- Written by wowtest --times: seconds per spec file, for -j to start the slowest first.\nreturn {\n")
	for _, key in ipairs(keys) do handle:write(string.format("\t[%q] = %.3f,\n", key, times[key])) end
	handle:write("}\n")
	handle:close()
end

-- Sorts entries ({ key, size }) for workers: files without a timing first,
-- largest first (they may be slow), then the timed ones, slowest first.
function Times.Order(entries, times)
	table.sort(entries, function(a, b)
		local timeA, timeB = times[a.key], times[b.key]
		if (timeA == nil) ~= (timeB == nil) then return timeA == nil end
		if timeA and timeA ~= timeB then return timeA > timeB end
		if a.size ~= b.size then return a.size > b.size end
		return a.key < b.key
	end)
	return entries
end

return Times
