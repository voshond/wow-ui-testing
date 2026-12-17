--[[
Blizzard's menus (Blizzard_Menu) and static popups (Blizzard_StaticPopup),
driven the way a player answers them: with clicks (wowmock/input.lua).

  Mock.PickMenu(text, ...)   clicks the entry `text` of the open menu; more
                             texts click through submenus ("Sort", "By name")
  Mock.AcceptPopup([text])   types `text` into the shown popup's edit box,
                             then clicks its first button
  Mock.CancelPopup()         clicks the shown popup's second button

Each raises an error that says what is open when there is nothing to pick.
]]
return function(Mock)
	local Methods = Mock.Methods

	-- A menu element's description: Blizzard_Menu's compositor owns the
	-- metatable of the frames it lays out, and keeps their fields there. Other
	-- frames read the widget method lookup, which has no such method.
	local function ElementDescription(frame)
		if Mock.GetMetatable(frame) == Mock.ClientMT then return nil end
		local get = frame.GetElementDescription
		if type(get) ~= "function" or get == Mock.ClientMT.__index.GetElementDescription then return nil end
		return get(frame)
	end

	-- The shown menu entries: { frame, text } in each open menu, deepest first.
	local function Entries()
		local entries = {}
		for _, frame in ipairs(Mock.objects) do
			local description = Methods.IsObjectType(frame, "Frame") and Methods.IsVisible(frame) and ElementDescription(frame)
			local text = description and MenuUtil.GetElementText(description)
			if text then entries[#entries + 1] = { frame = frame, text = text } end
		end
		table.sort(entries, function(a, b)
			return Methods.GetFrameLevel(a.frame) > Methods.GetFrameLevel(b.frame)
		end)
		return entries
	end

	local function Texts(entries)
		local texts = {}
		for _, entry in ipairs(entries) do texts[#texts + 1] = string.format("%q", entry.text) end
		return #texts > 0 and table.concat(texts, ", ") or "no menu is open"
	end

	function Mock.PickMenu(...)
		assert(select("#", ...) > 0, "Mock.PickMenu: give the text of an entry")
		for i = 1, select("#", ...) do
			local text, entries, picked = select(i, ...), Entries(), nil
			for _, entry in ipairs(entries) do
				if entry.text == text then picked = entry.frame; break end
			end
			if not picked then error(string.format("Mock.PickMenu: no entry %q (shown: %s)", text, Texts(entries)), 2) end
			-- A press on an entry with a submenu opens it, as in the client.
			if not Mock.Click(picked) then error(string.format("Mock.PickMenu: the entry %q takes no click", text), 2) end
		end
	end

	-- The static popup on top: the last one shown.
	local function ShownPopup(caller)
		local shown
		StaticPopup_ForEachShownDialog(function(dialog) shown = dialog end)
		if not shown then error(caller .. ": no static popup is shown", 3) end
		return shown
	end

	local function ClickButton(dialog, index, caller)
		local button = dialog:GetButton(index)
		if not (button and Methods.IsVisible(button)) then
			error(string.format("%s: the popup %s shows no button %d", caller, tostring(dialog.which), index), 3)
		end
		Mock.Click(button)
	end

	function Mock.AcceptPopup(text)
		local dialog = ShownPopup("Mock.AcceptPopup")
		if text ~= nil then
			local editBox = dialog:GetEditBox()
			if not Methods.IsVisible(editBox) then
				error("Mock.AcceptPopup: the popup " .. tostring(dialog.which) .. " has no edit box", 2)
			end
			editBox:SetText(text)
		end
		ClickButton(dialog, 1, "Mock.AcceptPopup")
	end

	function Mock.CancelPopup()
		ClickButton(ShownPopup("Mock.CancelPopup"), 2, "Mock.CancelPopup")
	end
end
