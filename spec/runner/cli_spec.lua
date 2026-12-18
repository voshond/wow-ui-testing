local Config = require("wowtest.config")

local function Run(args, config, prefix)
	local command = (prefix or "") .. Config.Quote(arg[-1] or "luajit") .. " wowtest/cli.lua --config "
		.. (config or "spec/fixtures/runner/wut.config.lua") .. " " .. args .. " 2>&1; echo \"exit=$?\""
	local handle = io.popen(command)
	local output = handle:read("*a")
	handle:close()
	return output, tonumber(output:match("exit=(%d+)%s*$"))
end

local function Has(output, text)
	return output:find(text, 1, true) ~= nil
end

describe("wowtest cli", function()
	it("runs every spec dir and fails on a failing test", function()
		local output, code = Run("")
		assert.equals(1, code, output)
		assert.is_true(Has(output, "Running 3 spec files"), output)
		assert.is_true(Has(output, "4 passed, 1 failed, 0 syntax errors"), output)
		assert.is_true(Has(output, "FAIL beta fails on purpose #broken"), output)
	end)

	it("passes when the filters leave out the failing test", function()
		local output, code = Run("--tag fast --tag slow")
		assert.equals(0, code, output)
		assert.is_true(Has(output, "3 passed, 0 failed"), output)
	end)

	it("narrows by test name with -t", function()
		local output, code = Run("-t 'adds numbers'")
		assert.equals(0, code, output)
		assert.is_true(Has(output, "1 passed, 0 failed"), output)
	end)

	it("narrows by folder, file and prefixed package", function()
		assert.is_true(Has(Run("nested/"), "Running 1 spec file\n"))
		assert.is_true(Has(Run("alpha_check.lua"), "Running 1 spec file\n"))
		local output, code = Run("pkg/")
		assert.equals(0, code, output)
		assert.is_true(Has(output, "1 passed, 0 failed"), output)
	end)

	it("fails a run that selects no tests", function()
		local output, code = Run("-t 'no such test'")
		assert.equals(1, code, output)
		assert.is_true(Has(output, "No tests matched the given filters."), output)
	end)

	it("runs spec files in parallel with -j and reports --times", function()
		local output, code = Run("-j 2 --times --tag fast --tag slow")
		assert.equals(0, code, output)
		assert.is_true(Has(output, "in 2 processes"), output)
		assert.is_true(Has(output, "(total, wall clock)"), output)
		assert.is_true(Has(output, "peak MB"), output)
		assert.is_true(Has(output, "3 passed, 0 failed"), output)
	end)

	it("fails the spec files of a killed worker and the files it never ran", function()
		local output, code = Run("-j 2", "spec/fixtures/runner/killed.config.lua", "WUT_FIXTURE_KILL=worker ")
		assert.equals(1, code, output)
		assert.is_true(Has(output, "FAIL killer_check.lua did not finish: its worker was killed by signal 9 (SIGKILL"), output)
		assert.is_true(Has(output, "  ok   slow_check.lua"), output)
		assert.is_true(Has(output, "FAIL late_check.lua did not run: the run stopped after a worker was killed"), output)
		assert.is_true(Has(output, "1 passed, 2 failed, 0 syntax errors"), output)
	end)

	it("reports its workers when SIGTERM stops the whole run, as a stopped systemd scope does", function()
		local handle = io.popen("command -v setsid")
		local setsid = handle:read("*l")
		handle:close()
		-- Without ffi (plain Lua 5.1) the parent cannot ignore SIGTERM.
		if not setsid or not pcall(require, "ffi") then return end
		local output, code = Run("-j 2", "spec/fixtures/runner/killed.config.lua", "WUT_FIXTURE_KILL=group setsid -w ")
		assert.equals(1, code, output)
		assert.is_true(Has(output, "FAIL killer_check.lua did not finish: its worker was killed by signal 15"), output)
		assert.is_true(Has(output, "FAIL late_check.lua did not run"), output)
		-- slow_check.lua may start before or after the signal, so it may pass or fail.
		assert.is_true(output:match("%d passed, [23] failed, 0 syntax errors") ~= nil, output)
	end)

	describe("--remote", function()
		local home

		before_each(function()
			local handle = io.popen("mktemp -d")
			home = handle:read("*l")
			handle:close()
		end)

		after_each(function()
			os.execute("rm -rf " .. Config.Quote(home))
		end)

		local function RunRemote(args, env)
			return Run(args, nil, (env or "") .. "WOWTEST_SSH=$PWD/spec/fixtures/runner/fake-ssh.sh WUT_FAKE_HOME="
				.. Config.Quote(home) .. " ")
		end

		it("runs spec files on the host next to the local workers", function()
			local output, code = RunRemote("-j 1 --remote fake:2")
			assert.equals(1, code, output)
			assert.is_true(Has(output, "Running 3 spec files in 1 processes + 2 on fake"), output)
			assert.is_true(Has(output, "4 passed, 1 failed, 0 syntax errors"), output)
			local handle = io.popen("ls -d " .. Config.Quote(home) .. "/.cache/wowtest-remote/*/project/wowtest")
			assert.is_not_nil(handle:read("*l"), output)
			handle:close()
		end)

		it("opens one login per 8 worker slots", function()
			local output = RunRemote("-j 1 --remote fake:20 --tag fast")
			assert.is_true(Has(output, "in 1 processes + 20 on fake"), output)
			assert.is_true(Has(output, "2 passed, 0 failed"), output)
			local handle = io.open(home .. "/logins")
			local logins = select(2, handle:read("*a"):gsub("\n", ""))
			handle:close()
			assert.equals(3, logins, output)
		end)

		it("prunes old and surplus copies on the host before it copies", function()
			local base = Config.Quote(home) .. "/.cache/wowtest-remote/"
			os.execute("mkdir -p " .. base .. "stale && touch -d '2 days ago' " .. base .. "stale")
			for n = 1, 7 do
				os.execute("mkdir -p " .. base .. "recent-" .. n .. " && touch -d '2 hours ago' " .. base .. "recent-" .. n)
			end
			local output = RunRemote("--remote fake:1 --tag fast")
			assert.is_true(Has(output, "2 passed, 0 failed"), output)
			local handle = io.popen("ls " .. base)
			local copies = {}
			for name in handle:lines() do copies[#copies + 1] = name end
			handle:close()
			assert.equals(6, #copies, table.concat(copies, " "))
			for _, name in ipairs(copies) do assert.is_true(name ~= "stale", name) end
		end)

		it("takes the host from WOWTEST_REMOTE", function()
			local output = RunRemote("--tag fast", "WOWTEST_REMOTE=fake:1 ")
			assert.is_true(Has(output, "in 1 processes + 1 on fake"), output)
			assert.is_true(Has(output, "2 passed, 0 failed"), output)
		end)

		it("warns and runs everything here when the host is down", function()
			local output, code = RunRemote("-j 2 --remote down:4 --tag fast --tag slow")
			assert.equals(0, code, output)
			assert.is_true(Has(output, "WARNING: remote down takes no workers (ssh failed: ssh: connect"), output)
			assert.is_true(Has(output, "in 2 processes\n"), output)
			assert.is_true(Has(output, "3 passed, 0 failed"), output)
		end)

		it("runs a file here again when its remote worker fails", function()
			local output, code = RunRemote("-j 1 --remote fake:1 --tag fast --tag slow", "WUT_FAKE_FAIL=1 ")
			assert.equals(0, code, output)
			assert.is_true(Has(output, "failed on fake (status 255); another worker runs it again"), output)
			assert.is_true(Has(output, "3 passed, 0 failed"), output)
		end)

		it("rejects a malformed host", function()
			assert.equals(2, select(2, RunRemote("--remote a:b:c")))
		end)
	end)

	it("isolates globals between spec files in a serial run", function()
		local output = Run("gamma alpha")
		assert.is_true(Has(output, "3 passed, 0 failed"), output)
		assert.is_nil(LEAKED_GLOBAL)
	end)

	it("counts syntax errors in the configured files", function()
		local output, code = Run("--tag fast", "spec/fixtures/runner/broken.config.lua")
		assert.equals(1, code, output)
		assert.is_true(Has(output, "Syntax check: 1 files, 1 errors"), output)
	end)

	it("rejects unknown options and a missing config", function()
		assert.equals(2, select(2, Run("--bogus")))
		assert.equals(2, select(2, Run("", "missing.lua")))
	end)
end)
