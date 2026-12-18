--[[
Remote workers for a parallel run: --remote HOST[:N] (or WOWTEST_REMOTE) adds N
worker slots on another machine next to the local -j ones. The run copies the
project (and the library, when it lives outside the project) to
~/.cache/wowtest-remote/<name>-<hash>/ on the host with rsync, then each slot
runs one spec file at a time there over ssh. A worker sends its result back
on fd 3, so the parent reads it like a local worker's result file.

The host needs ssh (key login, no prompt), rsync and luajit (or the local
interpreter's name). Each remote worker runs under nice, in its own memory
capped systemd scope when the host has systemd-run (WOWTEST_REMOTE_MEMORY,
default 3G). WOWTEST_SSH replaces the ssh command (the specs use a fake one).
]]
local Config = require("wowtest.config")
local Quote = Config.Quote

local Remote = {}

local BASE = ".cache/wowtest-remote"
-- Copies of the project skip what a spec never reads and what the host keeps
-- for itself (its own Blizzard source and proof art caches).
local EXCLUDES = { ".git", ".beluga", "node_modules", ".proof", ".proof-art", ".release", ".build",
	".client-source", ".client-source.lock", ".wut.lock", ".wut.new.*" }

-- { host, jobs } for "HOST" or "HOST:N" (jobs nil: the host's CPU count).
function Remote.Parse(text)
	local host, jobs = text:match("^([^:%s]+):(%d+)$")
	if host then return { host = host, jobs = tonumber(jobs) } end
	if not text:match("^[^:%s]+$") then error("--remote needs HOST or HOST:N, got '" .. text .. "'", 0) end
	return { host = text }
end

-- The remotes of the --remote options, else of WOWTEST_REMOTE (space separated).
function Remote.List(options, env)
	local texts = options
	if #texts == 0 and env then
		texts = {}
		for text in env:gmatch("%S+") do texts[#texts + 1] = text end
	end
	local remotes = {}
	for _, text in ipairs(texts) do remotes[#remotes + 1] = Remote.Parse(text) end
	return remotes
end

-- The folder on the host for the project in `cwd`: its name and a hash of its
-- path, so two worktrees of one repository do not share a copy.
function Remote.Folder(cwd)
	local hash = 5381
	for i = 1, #cwd do hash = (hash * 33 + cwd:byte(i)) % 4294967296 end
	return string.format("%s/%s-%08x", BASE, cwd:match("([^/]+)/*$") or "root", hash)
end

-- `path` as the host sees it from its copy of the project: relative paths and
-- paths inside `cwd` keep their place in the project; `libRoot` and paths in
-- it move to the library copy next to it.
function Remote.Map(path, cwd, libRoot)
	if path:sub(1, 1) ~= "/" then return path end
	if path == cwd then return "." end
	if path:sub(1, #cwd + 1) == cwd .. "/" then return path:sub(#cwd + 2) end
	if path == libRoot then return "../library" end
	if path:sub(1, #libRoot + 1) == libRoot .. "/" then return "../library/" .. path:sub(#libRoot + 2) end
	return path
end

-- True when the library lives outside the project and needs its own copy.
function Remote.CopiesLibrary(cwd, libRoot)
	return libRoot:sub(1, 1) == "/" and libRoot ~= cwd and libRoot:sub(1, #cwd + 1) ~= cwd .. "/"
end

local function Ssh()
	return os.getenv("WOWTEST_SSH") or "ssh"
end

-- sshd takes 10 sessions per connection (MaxSessions), so each shared
-- connection carries at most this many worker slots.
local SLOTS_PER_CONNECTION = 8

-- The ssh command over the shared connection `socket`, without the host.
local function SshCommand(socket)
	return Ssh() .. " -o BatchMode=yes -o ConnectTimeout=5 -S " .. Quote(socket)
end

-- Opens a shared connection to `host` on `socket` and runs `command` there.
local function Open(host, socket, command)
	return Ssh() .. " -o BatchMode=yes -o ConnectTimeout=5 -o ControlMaster=yes -o ControlPersist=120 -S "
		.. Quote(socket) .. " " .. Quote(host) .. " " .. Quote(command)
end

-- The output of `command` and whether it exited 0 (Lua 5.1's close() does not say).
local function Capture(command)
	local handle = io.popen(command .. "; echo \"exit=$?\"")
	local text = handle:read("*a")
	handle:close()
	return text, text:match("exit=(%d+)%s*$") == "0"
end

local function RsyncCommand(remote, from, to)
	local parts = { "rsync -a --delete -e", Quote(SshCommand(remote.sockets[1])) }
	for _, pattern in ipairs(EXCLUDES) do parts[#parts + 1] = "--exclude=" .. Quote(pattern) end
	parts[#parts + 1] = Quote(from .. "/")
	parts[#parts + 1] = Quote(remote.host .. ":" .. to .. "/")
	return "{ " .. table.concat(parts, " ") .. "; } 2>&1"
end

-- Opens the shared connections to `remote.host`, copies the project and the
-- library there and fills in remote.jobs, remote.folder and remote.wrap.
-- Returns true, or nil and why the host cannot take workers.
function Remote.Prepare(remote, cwd, libRoot, dir, index)
	remote.sockets = { dir .. "/ssh-" .. index .. "-1" }
	remote.folder = Remote.Folder(cwd)
	-- Prints the CPU count and whether systemd-run can cap a user scope; makes
	-- the copy's folder and drops copies nobody ran for two weeks.
	local probe = "mkdir -p " .. remote.folder .. "/project && touch " .. remote.folder
		.. " && find " .. BASE .. " -mindepth 1 -maxdepth 1 -mtime +14 -exec rm -rf {} + ;"
		.. " nproc; systemd-run --user --scope --quiet true 2>/dev/null && echo scope"
	local text, ok = Capture("{ " .. Open(remote.host, remote.sockets[1], probe) .. "; } 2>&1")
	if not ok then return nil, "ssh failed: " .. (text:match("[^\n]+") or "no answer") end
	remote.jobs = remote.jobs or tonumber(text:match("^%s*(%d+)")) or 1
	for n = 2, math.ceil(remote.jobs / SLOTS_PER_CONNECTION) do
		remote.sockets[n] = dir .. "/ssh-" .. index .. "-" .. n
		local _, opened = Capture(Open(remote.host, remote.sockets[n], "true") .. " 2>&1")
		if not opened then
			remote.sockets[n] = nil
			remote.jobs = (n - 1) * SLOTS_PER_CONNECTION
			break
		end
	end
	local memory = os.getenv("WOWTEST_REMOTE_MEMORY") or "3G"
	remote.wrap = text:find("scope", 1, true)
		and "nice -n 10 systemd-run --user --scope --quiet -p MemoryMax=" .. memory .. " -p MemorySwapMax=0 "
		or "nice -n 10 "
	text, ok = Capture(RsyncCommand(remote, cwd, remote.folder .. "/project"))
	if ok and Remote.CopiesLibrary(cwd, libRoot) then
		text, ok = Capture(RsyncCommand(remote, libRoot, remote.folder .. "/library"))
	end
	if not ok then return nil, "rsync failed: " .. (text:match("[^\n]+") or "no answer") end
	return true
end

-- The sh command for worker slot `slot` that runs the spec file "$2" on the
-- host and writes its result to "$1" (only when the worker reported one).
-- `child` is the worker's command line as the host sees it, up to --child.
function Remote.ChildCommand(remote, slot, child)
	local socket = remote.sockets[math.ceil(slot / SLOTS_PER_CONNECTION)]
	local command = "cd " .. remote.folder .. "/project && exec " .. remote.wrap .. child
		.. " --child /dev/fd/3 "
	return SshCommand(socket) .. " -n " .. Quote(remote.host) .. " " .. Quote(command)
		.. "\"'$2' 3>&1 1>&2\" > \"$1.part\" && mv \"$1.part\" \"$1\""
end

-- Closes the shared connections.
function Remote.Close(remote)
	for _, socket in ipairs(remote.sockets or {}) do
		os.execute(SshCommand(socket) .. " -O exit " .. Quote(remote.host) .. " >/dev/null 2>&1")
	end
end

return Remote
