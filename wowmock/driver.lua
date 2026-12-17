--[[
Runs a driver script on the mocked client: steps apart by ";" or a new line,
each acting like the client or a player and printing a short result.
wowmock/cli.lua runs one from the shell (README, Driving an addon).

A failing step prints its error and the run goes on. Errors the addon hands
to geterrorhandler() are collected instead of raised, as the client shows
them and carries on. Plain Lua 5.1: only tree and render load wowproof.
]]
local Driver = {}

Driver.STEPS = [[
  event NAME [ARG...]       fire an event (numbers, true, false, nil and
                            "quoted text" become those values)
  advance SECONDS           move the clock: timers, OnUpdate, animations
  click FRAME [BUTTON]      click the frame's centre (LeftButton)
  drag FRAME DX DY [BUTTON] press on the frame, move by DX DY, release
  wheel FRAME [DELTA]       turn the wheel over the frame (1 up, -1 down)
  cursor X Y                move the cursor (screen units from bottom left)
  slash LINE                run a slash command line
  press KEY                 press a key and run its binding
  tree [FRAME]              print the frame tree with rects and anchors
  errors                    list the errors so far
  render FILE [FRAME]       draw the frame to a PNG
  lua CODE                  run the rest of the script as Lua with Mock,
                            ns and frame; prints what it returns

FRAME is a global name with keys after it (MyPanel.Close); tree and render
use the setup's or scenario's frame when it is left out.]]

local Mock = require("wowmock")

-- A mistake in the script, not in the addon: it prints without a traceback.
local function Refuse(message) error({ refused = message }, 0) end

local function Reveal(value)
	if Mock.IsSecret(value) then return value.secretValue end
	return value
end

-- The steps of a script, as text. A lua step takes the rest of the script.
function Driver.Split(script)
	local steps, position = {}, 1
	while position <= #script do
		local start = script:find("[^%s;]", position)
		if not start then break end
		if script:match("^lua%s", start) or script:sub(start) == "lua" then
			steps[#steps + 1] = script:sub(start):gsub("%s+$", "")
			break
		end
		local stop = script:find("[;\n]", start) or #script + 1
		steps[#steps + 1] = script:sub(start, stop - 1):gsub("%s+$", "")
		position = stop + 1
	end
	return steps
end

-- Words apart by spaces; "double quotes" keep spaces in one word.
function Driver.Words(text)
	local words, quoted = {}, {}
	local position = 1
	while true do
		local start = text:find("%S", position)
		if not start then break end
		if text:sub(start, start) == '"' then
			local stop = text:find('"', start + 1, true) or Refuse("unclosed quote in " .. text)
			words[#words + 1], quoted[#words + 1] = text:sub(start + 1, stop - 1), true
			position = stop + 1
		else
			local stop = text:find("%s", start) or #text + 1
			words[#words + 1] = text:sub(start, stop - 1)
			position = stop
		end
	end
	return words, quoted
end

local LITERALS = { ["true"] = true, ["false"] = false }

local function Value(word, quoted)
	if quoted then return word end
	if word == "nil" then return nil end
	if LITERALS[word] ~= nil then return LITERALS[word] end
	return tonumber(word) or word
end

local function Number(word, what)
	return tonumber(word) or Refuse(what .. " must be a number, not " .. tostring(word))
end

local function IsFrame(value)
	return type(value) == "table" and rawget(value, "__state") ~= nil
end

-- A frame by its global name and the keys under it: "MyPanel.Close".
function Driver.Resolve(path)
	if not path then Refuse("which frame? give its global name") end
	local node
	for key in path:gmatch("[^%.]+") do
		if node == nil then node = rawget(_G, key) else node = node[key] end
		if node == nil then Refuse("no frame " .. path) end
	end
	if not IsFrame(node) then Refuse(path .. " is not a frame") end
	return node
end

-- How a step names a frame: its name, else its parent's and the key that
-- holds it.
function Driver.Label(frame)
	if frame == nil then return "nothing" end
	local name = Reveal(frame:GetName())
	if name then return name end
	local parent = frame.__state.parent
	if IsFrame(parent) then
		for key, value in pairs(parent) do
			if value == frame and type(key) == "string" then return Driver.Label(parent) .. "." .. key end
		end
	end
	return "an unnamed " .. frame:GetObjectType()
end

local function Text(...)
	local parts = {}
	for i = 1, select("#", ...) do parts[i] = tostring(Reveal((select(i, ...)))) end
	return table.concat(parts, " ")
end

local STEPS = {}
local NAMES = { "event", "advance", "click", "drag", "wheel", "cursor", "slash", "press", "tree", "errors", "render", "lua" }

function STEPS.event(run, words, quoted)
	local event = words[2] or Refuse("event needs a name")
	local args, count = {}, #words - 2
	for i = 3, #words do args[i - 2] = Value(words[i], quoted[i]) end
	local listeners = 0
	for _, obj in ipairs(Mock.objects) do
		if obj.__state.events and obj.__state.events[event] and obj.__state.scripts.OnEvent then listeners = listeners + 1 end
	end
	Mock.FireEvent(event, unpack(args, 1, count))
	return listeners .. (listeners == 1 and " frame listens" or " frames listen")
end

function STEPS.advance(run, words)
	Mock.Advance(Number(words[2], "advance's seconds"))
	return string.format("GetTime() %.1f", Mock.time)
end

local function Took(target, what)
	if not target then return "nothing took the " .. what end
	return Driver.Label(target) .. " took the " .. what
end

function STEPS.click(run, words)
	return Took(Mock.Click(Driver.Resolve(words[2]), words[3]), "click")
end

function STEPS.drag(run, words)
	local frame = Driver.Resolve(words[2])
	return Took(Mock.Drag(frame, Number(words[3], "drag's dx"), Number(words[4], "drag's dy"), words[5]), "drag")
end

function STEPS.wheel(run, words)
	local delta = words[3] and Number(words[3], "wheel's delta") or 1
	return Took(Mock.Wheel(Driver.Resolve(words[2]), delta), "wheel")
end

function STEPS.cursor(run, words)
	Mock.MoveCursor(Number(words[2], "cursor's x"), Number(words[3], "cursor's y"))
	return "over " .. Driver.Label(Mock.mouseFocus)
end

function STEPS.slash(run, words, quoted, text)
	local line = text:match("^slash%s+(.-)$")
	if not line or line == "" then Refuse("slash needs a command line") end
	return "SlashCmdList." .. Mock.Slash(line)
end

function STEPS.press(run, words)
	local action = Mock.Press(words[2] or Refuse("press needs a key"))
	return action and "ran " .. action or "no binding"
end

local function Target(run, name, what)
	if name then return Driver.Resolve(name) end
	return run.frame or Refuse(what .. " needs a frame: the setup returned none")
end

function STEPS.tree(run, words)
	local Layout, Tree = require("wowproof.layout"), require("wowproof.tree")
	local root, proof = Target(run, words[2], "tree"), run.Proof()
	local layout = Layout.New(proof.adapter, proof.screen, { measure = proof:Measurer(proof.scale) })
	if proof.adapter.Settle then proof.adapter.Settle(layout, root) end
	local text = Tree.Render(proof.adapter, layout, root)
	local lines = {}
	for line in text:gmatch("[^\n]+") do
		if line:sub(1, 1) ~= "#" then lines[#lines + 1] = line end
	end
	return #lines .. " lines", lines
end

function STEPS.errors(run)
	local lines = {}
	for index, err in ipairs(run.errors) do lines[index] = (err:gsub("\n", "\n       ")) end
	return #run.errors .. (#run.errors == 1 and " error" or " errors"), lines
end

function STEPS.render(run, words)
	local file = words[2] or Refuse("render needs a PNG file")
	local Tree = require("wowproof.tree")
	local root, proof = Target(run, words[3], "render"), run.Proof()
	local dir, base = file:match("^(.*)/([^/]+)$")
	local name = (base or file):gsub("%.png$", "")
	-- Each render writes where its FILE says; nothing else reads outDir.
	proof.outDir = dir or "."
	local entry = proof:Snapshot(root, name)
	local lines = {}
	if entry.gaps and #entry.gaps > 0 then
		local calls = 0
		for _, gap in ipairs(entry.gaps) do calls = calls + gap.count end
		lines[1] = string.format("%d calls the mock did not implement: %s", calls, Tree.FormatCounts(entry.gaps))
	end
	return entry.png, lines
end

function STEPS.lua(run, words, quoted, text)
	local code = text:match("^lua%s+(.*)$") or Refuse("lua needs code")
	local header = "local Mock, ns, frame = ...\n"
	local chunk = loadstring(header .. "return " .. code, "=lua") or assert(loadstring(header .. code, "=lua"))
	local results = { chunk(Mock, run.ns, run.frame) }
	if #results == 0 then return "done" end
	return Text(unpack(results, 1, table.maxn(results)))
end

-- options: script, ns and frame (what the setup returned), Proof (a function
-- that gives the wowproof instance, for tree and render), print. Returns the
-- number of steps run, of failed steps and the errors collected.
function Driver.Run(options)
	local print = options.print or print
	local run = { ns = options.ns, frame = options.frame, errors = {} }
	run.Proof = function()
		if not options.Proof then Refuse("tree and render need a proof section in the config") end
		local proof = options.Proof()
		run.Proof = function() return proof end
		return proof
	end
	_G.geterrorhandler = function()
		return function(err) run.errors[#run.errors + 1] = tostring(err) end
	end
	local steps, failed = Driver.Split(options.script), 0
	for _, text in ipairs(steps) do
		local chat = #Mock.messages
		local words, quoted
		local ok, result, lines = xpcall(function()
			words, quoted = Driver.Words(text)
			local step = STEPS[words[1]]
			if not step then Refuse("unknown step " .. words[1] .. "; the steps are " .. table.concat(NAMES, ", ")) end
			return step(run, words, quoted, text)
		end, function(err)
			if type(err) == "table" and err.refused then return err.refused end
			-- The traceback up to the driver's own frames.
			local lines = {}
			for line in debug.traceback(err, 2):gmatch("[^\n]+") do
				if line:find("wowmock/driver%.lua") then break end
				lines[#lines + 1] = line
			end
			return table.concat(lines, "\n")
		end)
		local shown = text:match("^[^\n]*")
		if ok then
			print(string.format("  ok   %-36s %s", shown, result))
		else
			failed = failed + 1
			run.errors[#run.errors + 1] = shown .. ": " .. tostring(result):match("^[^\n]*")
			print(string.format("  FAIL %s\n    %s", shown, tostring(result):gsub("\n", "\n    ")))
		end
		for i = chat + 1, #Mock.messages do
			local message = Mock.messages[i]
			print("       chat: " .. Text(unpack(message, 1, table.maxn(message))))
		end
		for _, line in ipairs(lines or {}) do print("       " .. line) end
	end
	print(string.format("%d steps, %d failed, %d errors", #steps, failed, #run.errors))
	return #steps, failed, run.errors
end

return Driver
