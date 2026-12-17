local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock

describe("wowmock menus and popups", function()
	local picked

	before_each(function()
		Mock.Install()
		Mock.InstallUI()
		picked = {}
	end)

	local function Owner()
		local owner = CreateFrame("Frame", nil, UIParent)
		owner:SetSize(50, 50)
		owner:SetPoint("CENTER")
		Mock.MoveCursor(400, 300)
		return owner
	end

	local function OpenMenu()
		MenuUtil.CreateContextMenu(Owner(), function(_, root)
			root:CreateTitle("Options")
			root:CreateButton("Rename", function() picked[#picked + 1] = "rename" end)
			root:CreateCheckbox("Locked", function() return false end, function() picked[#picked + 1] = "locked" end)
			local sort = root:CreateButton("Sort")
			sort:CreateButton("By name", function() picked[#picked + 1] = "by name" end)
		end)
	end

	it("picks an entry of Blizzard's open context menu, which then closes", function()
		OpenMenu()
		assert.is_true(Menu.GetManager():IsAnyMenuOpen())
		Mock.PickMenu("Rename")
		assert.same({ "rename" }, picked)
		assert.is_false(Menu.GetManager():IsAnyMenuOpen())
	end)

	it("toggles a checkbox and picks through a submenu", function()
		OpenMenu()
		Mock.PickMenu("Locked")
		assert.same({ "locked" }, picked)
		OpenMenu()
		Mock.PickMenu("Sort", "By name")
		assert.same({ "locked", "by name" }, picked)
	end)

	it("opens a context menu owned by a minimap button", function()
		local button = CreateFrame("Button", nil, Minimap)
		assert.is_nil(button.Health)
		MenuUtil.CreateContextMenu(button, function(_, root)
			root:CreateButton("Hide icon", function() picked[#picked + 1] = "hide" end)
		end)
		Mock.PickMenu("Hide icon")
		assert.same({ "hide" }, picked)
	end)

	it("names the shown entries when the text is not one of them", function()
		assert.has_error(function() Mock.PickMenu("Rename") end, 'Mock.PickMenu: no entry "Rename" (shown: no menu is open)')
		OpenMenu()
		local ok, err = pcall(Mock.PickMenu, "Delete")
		assert.is_false(ok)
		assert.is_not_nil(err:find('no entry "Delete" (shown: ', 1, true))
		assert.is_not_nil(err:find('"Rename"', 1, true))
	end)

	it("accepts the shown static popup with its edit box text, and cancels one", function()
		local answers = {}
		StaticPopupDialogs.WOWMOCK_NAME = {
			text = "Name for %s?", button1 = ACCEPT, button2 = CANCEL, hasEditBox = true,
			OnAccept = function(dialog, data) answers[#answers + 1] = { data, dialog:GetEditBox():GetText() } end,
			OnCancel = function(_, data) answers[#answers + 1] = { data, "cancelled" } end,
		}
		local dialog = StaticPopup_Show("WOWMOCK_NAME", "the marker", nil, 7)
		assert.equals("StaticPopup1", dialog:GetName())
		assert.equals("Name for the marker?", dialog:GetTextFontString():GetText())
		Mock.AcceptPopup("Camp")
		assert.same({ { 7, "Camp" } }, answers)
		assert.is_false(dialog:IsShown())
		StaticPopup_Show("WOWMOCK_NAME", "the marker", nil, 8)
		Mock.CancelPopup()
		assert.same({ 8, "cancelled" }, answers[2])
		assert.has_error(function() Mock.AcceptPopup() end, "Mock.AcceptPopup: no static popup is shown")
	end)
end)
