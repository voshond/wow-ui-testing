-- The largest file here, so a parallel run starts it first. WUT_FIXTURE_KILL
-- picks how it dies: "worker" SIGKILLs its own worker, as the OOM killer does;
-- "group" sends SIGTERM to its whole process group, as a stopped systemd scope does.
describe("killer", function()
	it("kills its own worker", function()
		-- Gives the other worker time to claim slow_check.lua first.
		os.execute("sleep 0.2")
		if os.getenv("WUT_FIXTURE_KILL") == "group" then
			os.execute("kill -TERM 0")
		else
			os.execute("kill -KILL $PPID")
		end
		os.execute("sleep 5")
	end)
end)
