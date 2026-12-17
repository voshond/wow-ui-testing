local Helpers = require("spec.mock.helpers")
local Mock = Helpers.Mock
local Blizzard = require("wowmock.blizzard")

local SOURCE = ".client-source/forever/Interface/AddOns"

describe("wowmock Blizzard addons", function()
	local dir

	before_each(function()
		dir = Blizzard.dir
		Blizzard.dir = "spec/fixtures/blizzard/AddOns"
		Mock.ClearExtensions()
		Mock.Extend("Blizzard_Fake", { globals = { "FakeLog", "FakeBaseMixin", "FakeMixin", "FakeFrame" } })
		Mock.Install()
	end)

	after_each(function()
		Blizzard.dir = dir
		Mock.ClearExtensions()
	end)

	it("reads [Family] paths, load tags and dependencies from a Blizzard TOC", function()
		local toc = Blizzard.Toc("Blizzard_Fake")
		local files = {}
		for _, path in ipairs(toc.files) do files[#files + 1] = path:match("Blizzard_Fake/(.*)$") end
		assert.same({ "Shared.lua", "Mainline/Family.lua", "Camelot.lua", "Debug.lua", "Broken.lua", "Frames.xml" }, files)
		assert.same({ "blizzard_fakebase", "Blizzard_NotThere" }, toc.dependencies)
	end)

	it("loads dependencies first, keeps going past a failing file in a survey and applies mixin=", function()
		local report = Blizzard.Load("Blizzard_Fake", { survey = true })
		assert.same({ "Base", "Shared", "Family", "Camelot", "Debug" }, FakeLog)
		assert.same({ "Blizzard_NotThere" }, report.missing)
		assert.equals(1, #report)
		assert.is_true(report[1].file:find("Blizzard_Fake/Broken.lua", 1, true) ~= nil)
		assert.is_true(report[1].error:find("FakeMissingFunction", 1, true) ~= nil)
		assert.equals("fake", FakeFrame.loadedKind)
		assert.equals(FakeBaseMixin.OnLoad, rawget(FakeFrame, "OnLoad"))
	end)

	it("loads only the listed files without dependencies, and raises a failure outside a survey", function()
		Blizzard.Load("Blizzard_Fake", { files = { "Shared.lua" } })
		assert.same({ "Shared" }, FakeLog)
		assert.has_error(function() Blizzard.Load("Blizzard_Fake", { files = { "Broken.lua" } }) end)
	end)

	it("builds BackdropTemplate from the pinned source, when present", function()
		local version = io.open(".client-source/forever/version.txt")
		if not version then
			assert.is_nil(os.getenv("WUT_REQUIRE_CLIENT_SOURCE"), "run bash scripts/update-client-source.sh --sync")
			return
		end
		version:close()
		Blizzard.dir = SOURCE
		Mock.InstallUI()
		Blizzard.Install()
		Blizzard.Load("Blizzard_SharedXMLBase", { files = { "Compat.lua", "TableUtil.lua" } })
		Blizzard.Load("Blizzard_SharedXML", { files = { "Mainline/NineSliceLayouts.lua", "NineSlice.lua", "Backdrop.xml" } })

		local frame = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
		assert.equals(BackdropTemplateMixin.SetBackdrop, rawget(frame, "SetBackdrop"))
		assert.is_nil(frame.GetNineSlicePiece)
		frame:SetSize(200, 100)
		frame:SetBackdrop(BACKDROP_DIALOG_32_32)
		assert.same({}, frame.__calls)
		frame:SetBackdropBorderColor(1, 0.5, 0)
		assert.equals("Interface\\DialogFrame\\UI-DialogBox-Border", frame.TopLeftCorner.__state.texture)
		assert.equals("Interface\\DialogFrame\\UI-DialogBox-Background", frame.Center.__state.texture)
		assert.same({ 32, 32 }, { frame.TopLeftCorner:GetSize() })
		assert.same({ 1, 0.5, 0, 1 }, frame.TopEdge.__state.vertexColor)
		assert.equals(BACKDROP_DIALOG_32_32.edgeFile, frame:GetBackdrop().edgeFile)
	end)
end)
