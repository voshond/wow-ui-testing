local print = print
local SCRIPT = arg[0]
local LIB_ROOT = SCRIPT:match("^(.*)/wowtest/cli%.lua$") or "."
local INTERPRETER = arg[-1] or "luajit"
package.path = LIB_ROOT .. "/?.lua;" .. LIB_ROOT .. "/?/init.lua;" .. package.path

local Args = require("wowtest.args")
local Assert = require("wowtest.assert")
local Config = require("wowtest.config")
local Filter = require("wowtest.filter")
local Suite = require("wowtest.suite")
local Times = require("wowtest.times")
local Remote = require("wowtest.remote")
local Quote = Config.Quote

local ok, options = pcall(Args.Parse, arg)
if not ok then
	io.stderr:write(options, "\n\n", Args.USAGE, "\n")
	os.exit(2)
end
if options.help then
	print(Args.USAGE)
	os.exit(0)
end

local Now = os.clock
-- A memory-capped systemd scope stops every process in it with SIGTERM once
-- the OOM killer hits one worker. The parent of a parallel run ignores SIGTERM
-- so it outlives its workers and reports the spec files they did not finish.
local IgnoreTerm = function() end
do
	local hasFfi, ffi = pcall(require, "ffi")
	if hasFfi then
		ffi.cdef([[
			typedef struct { long tv_sec; long tv_nsec; } wowtest_timespec;
			int clock_gettime(int, wowtest_timespec *);
			typedef void (*wowtest_handler)(int);
			wowtest_handler signal(int, wowtest_handler);
		]])
		local spec = ffi.new("wowtest_timespec")
		Now = function()
			ffi.C.clock_gettime(1, spec)
			return tonumber(spec.tv_sec) + tonumber(spec.tv_nsec) / 1e9
		end
		local SIGTERM, SIG_DFL, SIG_IGN = 15, ffi.cast("wowtest_handler", 0), ffi.cast("wowtest_handler", 1)
		IgnoreTerm = function() ffi.C.signal(SIGTERM, SIG_IGN) end
		-- Workers inherit the ignored SIGTERM from the parent: take it back.
		if options.child then ffi.C.signal(SIGTERM, SIG_DFL) end
	end
end
local startedAt = Now()

local function Lines(command)
	local lines = {}
	local handle = io.popen(command)
	for line in handle:lines() do lines[#lines + 1] = line end
	handle:close()
	return lines
end

local function ListFiles(command)
	local files = Lines(command)
	table.sort(files)
	return files
end

local function Exists(file)
	local handle = io.open(file)
	if handle then handle:close() end
	return handle ~= nil
end

local configOk, configFile = pcall(Config.Find, options.config, Exists)
local config
if configOk then
	configOk, config = pcall(Config.Load, configFile)
end
if not configOk then
	io.stderr:write(config or configFile, "\n")
	os.exit(2)
end

local hostPath = {}
for _, entry in ipairs(config.path) do hostPath[#hostPath + 1] = entry .. ";" end
package.path = table.concat(hostPath) .. "./?.lua;./?/init.lua;" .. package.path

if options.lint then
	if not config.lint then
		io.stderr:write(configFile .. " has no lint section (see the README, Linting globals)\n")
		os.exit(2)
	end
	local Lint = require("wowtest.lint")
	local luaCommand, tocCommand = Config.LintCommands(config)
	local own = {}
	for _, name in ipairs(config.lint.globals) do own[#own + 1] = name end
	for _, toc in ipairs(ListFiles(tocCommand)) do
		local handle = io.open(toc)
		for _, name in ipairs(Lint.TocGlobals(handle:read("*a"))) do own[#own + 1] = name end
		handle:close()
	end
	-- The client's names: the snapshot's, the frames Blizzard's XML names and
	-- every global wowmock defines.
	local Mock = require("wowmock")
	local Blizzard = require("wowmock.blizzard")
	Blizzard.Sync()
	local known = Lint.SnapshotNames(Mock.API.Snapshot())
	for name in pairs(Lint.XmlFrameNames(Blizzard.DEFAULT_DIR)) do known[name] = true end
	local before = {}
	for name in pairs(_G) do before[name] = true end
	for _, path in ipairs(config.lint.clientdata) do Mock.ClientData.Add(path) end
	Mock.Install()
	Mock.InstallUI()
	for name in pairs(_G) do
		if not before[name] and type(name) == "string" then known[name] = true end
	end
	local files = ListFiles(luaCommand)
	local problems = Lint.Check(files, { known = known, own = Lint.Matcher(own), allow = Lint.Matcher(config.lint.allow) })
	for _, problem in ipairs(problems) do print(string.format("%s:%d: %s", problem.file, problem.line, problem.text)) end
	print(string.format("Lint: %d files, %d problems", #files, #problems))
	os.exit(#problems == 0 and 0 or 1, true)
end

assert = Assert.Install(assert)
Suite.InstallDSL(_G)
if config.setup then dofile(config.setup) end

local filters = { names = options.names, tags = options.tags }

local function ReportFile(result)
	local tests = result.passed + result.failed
	if tests == 0 then return end
	local counts = result.failed > 0 and string.format("%d passed, %d failed", result.passed, result.failed)
		or string.format("%d passed", result.passed)
	io.write(string.format("  %-4s %-52s %-22s %6.2fs\n", result.failed > 0 and "FAIL" or "ok",
		result.file, counts, result.seconds))
	io.flush()
end

-- The process's peak resident memory in MB (Linux), or nil.
local function PeakMegabytes()
	local status = io.open("/proc/self/status")
	if not status then return nil end
	local kilobytes = status:read("*a"):match("VmHWM:%s*(%d+)")
	status:close()
	return kilobytes and tonumber(kilobytes) / 1024
end

if options.child then
	local key = options.paths[1]
	local result = Suite.RunFile(key, Config.SpecPath(config, key), filters, Now)
	ReportFile(result)
	local out = io.open(options.child, "w")
	out:write(string.format("return { file = %q, passed = %d, failed = %d, seconds = %.6f, peak = %s, failures = {\n",
		result.file, result.passed, result.failed, result.seconds, tostring(PeakMegabytes() or "nil")))
	for _, failure in ipairs(result.failures) do out:write(string.format("%q,\n", failure)) end
	out:write("} }\n")
	out:close()
	os.exit(0, true)
end

local syntaxErrors, syntaxSeconds = 0, 0
local syntaxCommand = Config.SyntaxCommand(config)
if syntaxCommand then
	local files = ListFiles(syntaxCommand)
	for _, file in ipairs(files) do
		local _, err = loadfile(file)
		if err then
			syntaxErrors = syntaxErrors + 1
			print("syntax error: " .. err)
		end
	end
	syntaxSeconds = Now() - startedAt
	print(string.format("Syntax check: %d files, %d errors (%.2fs)", #files, syntaxErrors, syntaxSeconds))
end

local files = {}
for _, entry in ipairs(config.specs) do
	for _, path in ipairs(ListFiles(Config.FindSpecsCommand(config, entry))) do
		local key = Config.SpecKey(entry, path)
		if Filter.SpecSelected(key, options.paths) then files[#files + 1] = key end
	end
end

local jobs = options.jobs
if jobs == 0 then
	jobs = tonumber(Lines("nproc 2>/dev/null || sysctl -n hw.ncpu 2>/dev/null || echo 1")[1]) or 1
end

local remotesOk, remotes = pcall(Remote.List, options.remotes, os.getenv("WOWTEST_REMOTE"))
if not remotesOk then
	io.stderr:write(remotes, "\n")
	os.exit(2)
end
local parallel = (jobs and jobs > 1 or #remotes > 0) and #files > 1
local dir = parallel and Lines("mktemp -d")[1]
local ready = {}
local cwd = Lines("pwd")[1]
local libRoot = LIB_ROOT:sub(1, 1) == "/" and LIB_ROOT or cwd .. "/" .. LIB_ROOT
if parallel then
	for index, remote in ipairs(remotes) do
		local prepared, reason = Remote.Prepare(remote, cwd, libRoot, dir, index)
		if prepared then
			ready[#ready + 1] = remote
		else
			-- Loud on purpose: the run goes on, slower, with the local workers only.
			print(string.format("WARNING: remote %s takes no workers (%s); running its share here", remote.host, reason))
			Remote.Close(remote)
		end
	end
end
jobs = jobs or 1
local placement = string.format("%d processes", jobs)
for _, remote in ipairs(ready) do placement = placement .. string.format(" + %d on %s", remote.jobs, remote.host) end
print(string.format("Running %d spec file%s%s", #files, #files == 1 and "" or "s",
	parallel and " in " .. placement or ""))
io.flush()

local results, passed, failed, failures = {}, 0, 0, {}

local function Collect(result)
	results[#results + 1] = result
	passed, failed = passed + result.passed, failed + result.failed
	for _, failure in ipairs(result.failures) do failures[#failures + 1] = failure end
end

if parallel then
	local order = {}
	for index, key in ipairs(files) do
		local handle = io.open(Config.SpecPath(config, key))
		order[index] = { index = index, key = key, size = handle:seek("end") }
		handle:close()
	end
	Times.Order(order, Times.Load(Times.Path(configFile)))
	-- Workers claim files from one queue, slowest first. With remotes, the
	-- local workers take it from the other end, so the bigger host gets the
	-- long files and the two meet in the middle.
	local function WriteList(name, first, last, step)
		local list = io.open(dir .. "/" .. name, "w")
		for i = first, last, step do list:write(dir, "/", order[i].index, ".lua ", order[i].key, "\n") end
		list:close()
	end
	WriteList("files", 1, #order, 1)
	WriteList("reversed", #order, 1, -1)
	local function Forward(map)
		local forward = { "--config", Quote(map(configFile)) }
		for _, text in ipairs(options.names) do forward[#forward + 1] = "-t " .. Quote(text) end
		for _, tag in ipairs(options.tags) do forward[#forward + 1] = "--tag " .. Quote(tag) end
		return table.concat(forward, " ")
	end
	-- One sh loop per worker slot: it claims a file (mkdir is atomic), runs it
	-- and leaves the exit status next to the result. A local worker killed by
	-- a signal stops the run: no slot claims another file. A remote worker that
	-- fails without a result hands its file back once and ends its slot; the
	-- local slots wait for the remote ones, so they run what comes back.
	local slot = [[
dir="$1" list="$2" mark="$3"
run() { %s; }
while :; do
	claimed=
	while read -r result key; do
		[ -e "$dir/stop" ] && break 2
		mkdir "$result.claim" 2>/dev/null || continue
		claimed=1
		run "$result" "$key"; code=$?
		%s
	done < "$dir/$list"
	[ -n "$claimed" ] && continue
	[ -n "$mark" ] && break
	set -- "$dir"/remote.*
	[ -e "$1" ] || break
	sleep 1
done
[ -z "$mark" ] || rm -f "$dir/$mark"
]]
	local localSlot = string.format(slot,
		Quote(INTERPRETER) .. " " .. Quote(SCRIPT) .. " " .. Forward(function(path) return path end)
			.. ' --child "$1" "$2"',
		'echo $code > "$result.exit"; [ $code -le 128 ] || touch "$dir/stop"')
	local remoteFailed = [[
		if [ $code -eq 0 ]; then echo 0 > "$result.exit"
		elif [ ! -e "$result.retry" ]; then
			touch "$result.retry"; rm -f "$result.part"; rmdir "$result.claim"
			echo "wowtest: $key failed on %s (status $code); another worker runs it again" >&2
			break 2
		else echo $code > "$result.exit"; fi]]
	local commands = {}
	for index, remote in ipairs(ready) do
		local function Map(path) return Remote.Map(path, cwd, libRoot) end
		local child = INTERPRETER:match("([^/]+)$") .. " " .. Quote(Map(SCRIPT)) .. " " .. Forward(Map)
		for n = 1, remote.jobs do
			local script = string.format(slot, Remote.ChildCommand(remote, n, child), remoteFailed:format(remote.host))
			local mark = "remote." .. index .. "." .. n
			io.open(dir .. "/" .. mark, "w"):close()
			commands[#commands + 1] = "sh -c " .. Quote(script) .. " slot " .. Quote(dir) .. " files " .. mark .. " &"
		end
	end
	for _ = 1, jobs do
		commands[#commands + 1] = "sh -c " .. Quote(localSlot) .. " slot " .. Quote(dir) .. " "
			.. (#ready > 0 and "reversed" or "files") .. " '' &"
	end
	IgnoreTerm()
	os.execute(table.concat(commands, "\n") .. "\nwait")
	for _, remote in ipairs(ready) do Remote.Close(remote) end
	for index, key in ipairs(files) do
		local result = dir .. "/" .. index .. ".lua"
		local chunk = loadfile(result)
		if chunk then
			Collect(chunk())
		else
			local exit = io.open(result .. ".exit")
			local code = exit and tonumber(exit:read("*l"))
			if exit then exit:close() end
			local reason = not code and "did not run: the run stopped after a worker was killed"
				or code == 255 and "did not finish: its remote worker failed twice (ssh status 255)"
				or code > 128 and string.format("did not finish: its worker was killed by signal %d%s", code - 128,
					code == 137 and " (SIGKILL, from a memory cap or the OOM killer)" or "")
				or string.format("did not finish: its worker exited with status %d before it reported a result", code)
			Collect({ file = key, passed = 0, failed = 1, seconds = 0, failures = { key .. " " .. reason } })
		end
	end
	os.execute("rm -rf " .. Quote(dir))
else
	for _, key in ipairs(files) do
		Collect(Suite.RunFile(key, Config.SpecPath(config, key), filters, Now))
		ReportFile(results[#results])
	end
end

print()
if options.times then
	Times.Save(Times.Path(configFile), results)
	table.sort(results, function(a, b) return a.seconds > b.seconds end)
	-- Parallel workers run one spec file each, so their peak memory is that file's.
	print(string.format("%8s %6s %9s %7s  %s", "seconds", "tests", "per test", "peak MB", "spec"))
	for _, result in ipairs(results) do
		local tests = result.passed + result.failed
		local peak = result.peak and string.format("%7d", result.peak) or string.format("%7s", "")
		print(string.format("%8.2f %6d %9.3f %s  %s", result.seconds, tests, result.seconds / math.max(tests, 1), peak,
			result.file))
	end
	if syntaxCommand then print(string.format("%8.2f %6s %9s %7s  %s", syntaxSeconds, "", "", "", "(syntax check)")) end
	print(string.format("%8.2f %6d %9s %7s  %s", Now() - startedAt, passed + failed, "", "", "(total, wall clock)"))
end
for _, failure in ipairs(failures) do print("FAIL " .. failure) end
local selectedNothing = passed + failed == 0
if selectedNothing then print("No tests matched the given filters.") end
print(string.format("%d passed, %d failed, %d syntax errors", passed, failed, syntaxErrors))
os.exit((failed == 0 and syntaxErrors == 0 and not selectedNothing) and 0 or 1, true)
