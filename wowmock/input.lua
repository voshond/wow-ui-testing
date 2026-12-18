--[[
Mouse and keyboard input, driven the way a player gives it.

The cursor (Mock.cursor, screen units from the bottom left) is off screen
until Mock.MoveCursor or a driver puts it somewhere. Hit tests then find the
frame on top under it, as the client does: shown frames that take the mouse
for that input, whose rect less its hit rect insets holds the cursor, the
highest strata, then level, then the frame created last. Moving the cursor
runs OnLeave and OnEnter when that frame changes.

Mock.Click, Mock.Drag and Mock.Wheel aim at a frame's centre (or a point in
it) and act on whatever is on top there, so a frame that doesn't take the
mouse lets the input through to the one below. A frame without a rect can't
be aimed at: it gets the input itself when it takes it.

Mock.Slash runs a slash command line through SlashCmdList. Mock.Press runs the
binding of a key (SetBinding, an addon's Bindings.xml); Escape
closes UISpecialFrames, as the client's TOGGLEGAMEMENU does, and M toggles
Blizzard's world map once Blizzard.LoadWorldMap loaded it (TOGGLEWORLDMAP).

Stand-ins, not checked in game: a disabled button eats clicks and drags
without running OnMouseDown or OnMouseUp; a drag never clicks; the wheel goes
to the topmost frame under the cursor that takes it.
]]
return function(Mock)
	local Methods = Mock.Methods
	local Input = {}

	local function Reveal(value)
		if Mock.IsSecret(value) then return value.secretValue end
		return value
	end

	local function IsButton(frame) return Methods.IsObjectType(frame, "Button") end

	-- Mouse state. Like the client, buttons take the mouse until told not to;
	-- EnableMouse turns clicks and motion on or off together.
	local function Enabled(frame, key)
		local enabled = frame.__state[key]
		if enabled == nil then return IsButton(frame) end
		return enabled == true
	end
	function Methods:SetMouseClickEnabled(enabled) self.__state.mouseClickEnabled = enabled == true end
	function Methods:SetMouseMotionEnabled(enabled) self.__state.mouseMotionEnabled = enabled == true end
	function Methods:EnableMouse(enabled)
		self.__state.mouseClickEnabled, self.__state.mouseMotionEnabled = enabled == true, enabled == true
	end
	function Methods:EnableMouseMotion(enabled) self.__state.mouseMotionEnabled = enabled == true end
	function Methods:IsMouseClickEnabled() return Enabled(self, "mouseClickEnabled") end
	function Methods:IsMouseMotionEnabled() return Enabled(self, "mouseMotionEnabled") end
	function Methods:IsMouseEnabled() return Enabled(self, "mouseClickEnabled") or Enabled(self, "mouseMotionEnabled") end
	function Methods:EnableMouseWheel(enabled) self.__state.mouseWheelEnabled = enabled == true end
	function Methods:IsMouseWheelEnabled() return self.__state.mouseWheelEnabled == true end
	function Methods:SetMotionScriptsWhileDisabled(enabled) self.__state.motionWhileDisabled = enabled == true end
	function Methods:GetMotionScriptsWhileDisabled() return self.__state.motionWhileDisabled == true end

	-- The rect the mouse hits shrinks by the insets (grows by negative ones).
	function Methods:SetHitRectInsets(left, right, top, bottom)
		self.__state.hitRectInsets = { left or 0, right or 0, top or 0, bottom or 0 }
	end
	function Methods:GetHitRectInsets()
		local insets = self.__state.hitRectInsets or { 0, 0, 0, 0 }
		return insets[1], insets[2], insets[3], insets[4]
	end

	-- Like the client, a frame without its own strata is in its parent's.
	local function Strata(frame)
		local node = frame
		while type(node) == "table" and rawget(node, "__state") do
			if node.__state.strata then return node.__state.strata end
			node = node.__state.parent
		end
		return "MEDIUM"
	end
	function Methods:GetFrameStrata() return Strata(self) end

	function Methods:SetChecked(checked) self.__state.checked = checked and true or false end
	function Methods:GetChecked() return self.__state.checked == true end

	-- Clicks: RegisterForClicks tokens ("LeftButtonUp", "AnyDown"); a button
	-- takes "LeftButtonUp" until it registers.
	function Methods:RegisterForClicks(...) self.__state.clicks = { ... } end
	function Methods:RegisterForDrag(...) self.__state.dragButtons = { ... } end

	local function Registered(frame, button, down)
		local direction = down and "Down" or "Up"
		for _, token in ipairs(frame.__state.clicks or { "LeftButtonUp" }) do
			if token == "Any" .. direction or token == button .. direction then return true end
		end
		return false
	end

	-- A check button flips before its click scripts run.
	local function RunClick(frame, button, down)
		if Methods.IsObjectType(frame, "CheckButton") then frame.__state.checked = not frame.__state.checked end
		Methods.RunScript(frame, "PreClick", button, down)
		Methods.RunScript(frame, "OnClick", button, down)
		Methods.RunScript(frame, "PostClick", button, down)
	end

	-- Like the client, Click runs a button's click scripts while it is enabled.
	function Methods:Click(button, down)
		if Methods.IsEnabled(self) then RunClick(self, button or "LeftButton", down == true) end
	end

	-- Moving: frames that StartMoving follow the cursor until StopMovingOrSizing.
	function Methods:SetMovable(movable) self.__state.movable = movable == true end
	function Methods:IsMovable() return self.__state.movable == true end
	function Methods:StartMoving()
		if not self.__state.movable then error("Frame " .. tostring(self.__state.name) .. " is not movable", 2) end
		self.__state.moving = true
	end
	function Methods:StopMovingOrSizing() self.__state.moving = nil end

	-- Hit testing ---------------------------------------------------------------

	local TAKES = {
		click = Methods.IsMouseClickEnabled,
		motion = Methods.IsMouseEnabled,
		wheel = Methods.IsMouseWheelEnabled,
	}

	local function Visible(frame) return Reveal(Methods.IsVisible(frame)) == true end

	-- Like the client, a frame without anchors has no rect to point at.
	local function Rect(layout, height, frame)
		if #frame.__state.points == 0 then return nil end
		return Mock.LayoutRect(layout, height, frame)
	end

	local function Hits(layout, height, frame, x, y)
		local left, bottom, width, rectHeight, scale = Rect(layout, height, frame)
		if not left then return false end
		local insetLeft, insetRight, insetTop, insetBottom = Methods.GetHitRectInsets(frame)
		return x >= left + insetLeft * scale and x <= left + width - insetRight * scale
			and y >= bottom + insetBottom * scale and y <= bottom + rectHeight - insetTop * scale
	end

	-- The frame on top under the cursor that takes `kind` input, or nil.
	local function Top(kind, layout, height)
		local cursor = Mock.cursor
		if cursor.offscreen then return nil end
		if not layout then layout, height = Mock.ScreenLayout() end
		local STRATA = require("wowproof.scene").STRATA_INDEX
		local best, bestStrata, bestLevel
		for _, frame in ipairs(Mock.objects) do
			if TAKES[kind](frame) and Visible(frame) and Hits(layout, height, frame, cursor.x, cursor.y) then
				local strata, level = STRATA[Strata(frame)] or STRATA.MEDIUM, frame.__state.level or 0
				if not best or strata > bestStrata or strata == bestStrata and level >= bestLevel then
					best, bestStrata, bestLevel = frame, strata, level
				end
			end
		end
		return best
	end

	-- Like the client, the world has the mouse when no frame does.
	local function GetMouseFoci() return { Top("motion") or _G.WorldFrame } end

	-- Geometry only, like the client: the cursor is in the rect grown by the
	-- offsets. A frame Mock.SetHovered put the mouse over is always under it.
	function Methods:IsMouseOver(top, bottom, left, right)
		if self.__state.hovered then return true end
		local cursor = Mock.cursor
		if cursor.offscreen then return false end
		local layout, height = Mock.ScreenLayout()
		local x, y, width, rectHeight, scale = Rect(layout, height, self)
		if not x then return false end
		return cursor.x >= x + (left or 0) * scale and cursor.x <= x + width + (right or 0) * scale
			and cursor.y >= y + (bottom or 0) * scale and cursor.y <= y + rectHeight + (top or 0) * scale
	end

	-- Hover ---------------------------------------------------------------------

	-- Puts the mouse over a frame (or takes it away), running OnEnter or
	-- OnLeave when that changes. Its HIGHLIGHT layer draws while it is hovered.
	function Mock.SetHovered(frame, hovered)
		hovered = hovered ~= false
		if (frame.__state.hovered == true) == hovered then return end
		frame.__state.hovered = hovered
		frame:RunScript(hovered and "OnEnter" or "OnLeave", true)
	end

	-- Like the client, a disabled button runs no motion scripts unless
	-- SetMotionScriptsWhileDisabled, and click-only frames run none.
	local function Hover(frame, hovered)
		frame.__state.hovered = hovered
		local runs = Methods.IsEnabled(frame) or frame.__state.motionWhileDisabled
		if runs and Methods.IsMouseMotionEnabled(frame) then
			Methods.RunScript(frame, hovered and "OnEnter" or "OnLeave", true)
		end
	end

	local function Refocus(layout, height)
		local focus = Top("motion", layout, height)
		local previous = Mock.mouseFocus
		if focus == previous then return end
		Mock.mouseFocus = focus
		if previous then Hover(previous, false) end
		if focus then Hover(focus, true) end
	end

	-- Puts the cursor at (x, y) on the screen.
	function Mock.MoveCursor(x, y)
		Mock.cursor = { x = x, y = y }
		Refocus()
	end

	-- Puts the cursor on `frame`, at (x, y) from its bottom left in its own
	-- units (its centre when nil), and returns the frame on top there taking
	-- `kind` input. A frame without a rect gets the input itself when it takes it.
	local function Aim(frame, kind, x, y)
		local layout, height = Mock.ScreenLayout()
		local left, bottom, width, rectHeight, scale = Rect(layout, height, frame)
		if not left then
			if TAKES[kind](frame) and Visible(frame) then return frame end
			return nil
		end
		Mock.cursor = {
			x = left + (x and x * scale or width / 2),
			y = bottom + (y and y * scale or rectHeight / 2),
		}
		Refocus(layout, height)
		return Top(kind, layout, height)
	end

	-- Drivers -------------------------------------------------------------------

	-- Clicks `button` ("LeftButton" when nil) on `frame` at (x, y) in it:
	-- OnMouseDown, its OnClick when registered for down, OnMouseUp, its OnClick
	-- when registered for up. Returns the frame that took the click, or nil.
	function Mock.Click(frame, button, x, y)
		button = button or "LeftButton"
		local target = Aim(frame, "click", x, y)
		if not target or not Methods.IsEnabled(target) then return target end
		local clicks = IsButton(target)
		Mock.buttonsDown[button] = true
		Methods.RunScript(target, "OnMouseDown", button)
		if clicks and Registered(target, button, true) then RunClick(target, button, true) end
		Mock.buttonsDown[button] = nil
		Methods.RunScript(target, "OnMouseUp", button)
		if clicks and Registered(target, button, false) then RunClick(target, button, false) end
		return target
	end

	local function DragsWith(frame, button)
		for _, token in ipairs(frame.__state.dragButtons or {}) do
			if token:find(button, 1, true) == 1 then return true end
		end
		return false
	end

	-- Like the client, a moving frame keeps its anchors and moves by the
	-- cursor's travel in its own units.
	local function MoveFrames(dx, dy)
		for _, frame in ipairs(Mock.objects) do
			if frame.__state.moving then
				local scale = Methods.GetEffectiveScale(frame)
				for _, point in ipairs(frame.__state.points) do
					if point[1] ~= "ALL" then point[4], point[5] = point[4] + dx / scale, point[5] + dy / scale end
				end
			end
		end
	end

	-- Presses `button` ("LeftButton" when nil) on `frame`, moves the cursor
	-- by (dx, dy) screen units and releases it: OnMouseDown, OnDragStart when
	-- the frame registered the button for drag, OnDragStop, OnMouseUp.
	-- Returns the frame that took the press, or nil.
	function Mock.Drag(frame, dx, dy, button)
		button = button or "LeftButton"
		local target = Aim(frame, "click")
		if not target or not Methods.IsEnabled(target) then return target end
		local drags = DragsWith(target, button)
		Mock.buttonsDown[button] = true
		Methods.RunScript(target, "OnMouseDown", button)
		if drags then Methods.RunScript(target, "OnDragStart", button) end
		Mock.cursor = { x = Mock.cursor.x + dx, y = Mock.cursor.y + dy }
		MoveFrames(dx, dy)
		if drags then Methods.RunScript(target, "OnDragStop", button) end
		Mock.buttonsDown[button] = nil
		Methods.RunScript(target, "OnMouseUp", button)
		Refocus()
		return target
	end

	-- Turns the wheel over `frame` (1 up, -1 down): OnMouseWheel on the frame
	-- on top there that takes the wheel. Returns that frame, or nil.
	function Mock.Wheel(frame, delta)
		local target = Aim(frame, "wheel")
		if target then Methods.RunScript(target, "OnMouseWheel", delta) end
		return target
	end

	-- Keyboard ------------------------------------------------------------------

	-- Runs a typed slash command line ("/cmd rest") like the chat box: the
	-- SlashCmdList handler whose SLASH_<KEY><n> matches gets the rest.
	function Mock.Slash(line)
		local command, rest = line:match("^(/%S+)%s*(.-)$")
		if not command then error("Mock.Slash: not a slash command: " .. tostring(line), 2) end
		command = command:lower()
		for key, handler in pairs(SlashCmdList) do
			local index = 1
			-- (Formatted, not concatenated: scripts/global_tables.py keeps every
			-- GlobalString of a concatenated prefix.)
			local alias = rawget(_G, ("SLASH_%s%d"):format(key, index))
			while alias do
				if alias:lower() == command then
					Mock.RunTainted(handler, rest)
					return key
				end
				index = index + 1
				alias = rawget(_G, ("SLASH_%s%d"):format(key, index))
			end
		end
		error("Mock.Slash: no handler for " .. command, 2)
	end

	-- Like the client's CloseSpecialWindows: hides every shown frame named in
	-- UISpecialFrames and says whether it hid one.
	local function CloseSpecialWindows()
		local found
		for _, name in ipairs(UISpecialFrames) do
			local frame = rawget(_G, name)
			if frame and Reveal(frame:IsShown()) then
				frame:Hide()
				found = true
			end
		end
		return found
	end

	-- Binding actions Blizzard's Bindings.xml defines; addons add theirs.
	local function BlizzardBindings()
		return {
			-- Closes special windows, or else opens or closes the game menu.
			TOGGLEGAMEMENU = function()
				if not Mock.RunUntainted(CloseSpecialWindows) then Mock.gameMenuShown = not Mock.gameMenuShown end
			end,
			-- Bindings_Camelot.xml's: Blizzard's world map (Blizzard.LoadWorldMap); nothing without it.
			TOGGLEWORLDMAP = function()
				if rawget(_G, "WorldMapFrame") then Mock.RunUntainted(ToggleWorldMap) end
			end,
		}
	end
	local DEFAULT_KEYS = { ESCAPE = "TOGGLEGAMEMENU", M = "TOGGLEWORLDMAP" }

	-- Override bindings (SetOverrideBinding*): Mock.overrideBindings[owner][KEY]
	-- = command. A priority override wins over others; else the latest wins.
	local overrideOrder = 0
	local function OverrideFor(key)
		local best
		for _, keys in pairs(Mock.overrideBindings) do
			local binding = keys[key]
			if binding and (not best or (binding.priority and not best.priority)
				or (binding.priority == best.priority and binding.order > best.order)) then
				best = binding
			end
		end
		return best and best.command
	end
	local function SetOverride(owner, isPriority, key, command)
		Mock.overrideBindings[owner] = Mock.overrideBindings[owner] or {}
		overrideOrder = overrideOrder + 1
		Mock.overrideBindings[owner][key:upper()] = command and { command = command, priority = isPriority == true,
			order = overrideOrder } or nil
	end

	-- The <Binding> entries of an addon's Bindings.xml: each body runs as a
	-- chunk with `keystate` ("down") set, like the client's.
	function Mock.LoadBindings(document, path)
		for _, root in ipairs(document.children) do
			for _, binding in ipairs(root.tag == "Bindings" and root.children or {}) do
				local name, body = binding.attributes.name, binding.text
				if binding.tag == "Binding" and name and body and body:find("%S") then
					local chunk = assert(loadstring("local keystate = ...; " .. body, "@" .. path))
					Mock.bindingActions[name] = function(keystate) Mock.RunTainted(chunk, keystate) end
				end
			end
		end
	end

	-- Presses `key` ("M", "CTRL-M", "ESCAPE") and runs its binding: a
	-- "CLICK <button>:<mouse button>" binding clicks that button as it
	-- registered, any other runs its action. (The client's SetBindingClick
	-- has no Lua evidence in the snapshot, so the mock leaves it out.)
	-- Returns the action, or nil when the key has none.
	function Mock.Press(key)
		key = key:upper()
		local action = OverrideFor(key) or Mock.bindings[key] or DEFAULT_KEYS[key]
		if not action then return nil end
		local name, button = action:match("^CLICK ([^:]+):?(.*)$")
		if name then
			local frame = rawget(_G, name)
			if not frame then error("Mock.Press: " .. key .. " clicks unknown button " .. name, 2) end
			button = button ~= "" and button or "LeftButton"
			if Methods.IsEnabled(frame) then
				if Registered(frame, button, true) then RunClick(frame, button, true) end
				if Registered(frame, button, false) then RunClick(frame, button, false) end
			end
			return action
		end
		local run = Mock.bindingActions[action]
		if not run then error("Mock.Press: no handler for binding " .. action, 2) end
		run("down")
		return action
	end

	-- Fresh input state and its globals, for Mock.Install.
	function Input.Install()
		Mock.cursor = { x = 0, y = 0, offscreen = true }
		Mock.mouseFocus = nil
		Mock.buttonsDown = {}
		Mock.bindings = {}
		Mock.bindingActions = BlizzardBindings()
		Mock.gameMenuShown = false
		_G.GetCursorPosition = function() return Mock.cursor.x, Mock.cursor.y end
		_G.GetMouseFoci = GetMouseFoci
		_G.IsMouseButtonDown = function(button)
			if button then return Mock.buttonsDown[button] == true end
			return next(Mock.buttonsDown) ~= nil
		end
		_G.CloseSpecialWindows = CloseSpecialWindows
		Mock.overrideBindings = {}
		_G.SetOverrideBinding = function(owner, isPriority, key, command) SetOverride(owner, isPriority, key, command) end
		_G.SetOverrideBindingClick = function(owner, isPriority, key, buttonName, mouseButton)
			SetOverride(owner, isPriority, key, "CLICK " .. buttonName .. ":" .. (mouseButton or "LeftButton"))
		end
		_G.ClearOverrideBindings = function(owner) Mock.overrideBindings[owner] = nil end
		_G.SetBinding = function(key, command)
			Mock.bindings[key:upper()] = command
			return true
		end
		_G.GetBindingAction = function(key) return Mock.bindings[key:upper()] or "" end
		_G.GetBindingKey = function(command)
			local keys = {}
			for key, action in pairs(Mock.bindings) do
				if action == command then keys[#keys + 1] = key end
			end
			table.sort(keys)
			return unpack(keys)
		end
	end

	return Input
end
