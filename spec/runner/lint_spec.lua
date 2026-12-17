local Config = require("wowtest.config")
local Lint = require("wowtest.lint")

local function Check(source, options)
	local path = os.tmpname()
	local handle = assert(io.open(path, "w"))
	handle:write(source)
	handle:close()
	options = options or {}
	local problems = Lint.Check({ path }, {
		known = options.known or {}, own = Lint.Matcher(options.own or {}), allow = Lint.Matcher(options.allow or {}),
	})
	os.remove(path)
	local texts = {}
	for _, problem in ipairs(problems) do texts[#texts + 1] = problem.line .. ": " .. problem.text end
	return texts
end

describe("wowtest lint", function()
	it("reports global writes and unknown reads with their lines, in nested functions too", function()
		assert.same({ "1: writes the global Leak", "3: reads the unknown global Typo" },
			Check("Leak = 1\nlocal function f()\n\treturn Typo, pairs, Leak\nend\n"))
	end)

	it("takes the addon's own globals, allowed names and the client's names", function()
		local source = "MyAddonDB = MyAddonDB or {}\nSLASH_MY1 = '/my'\nreturn LibStub, CreateFrame, Other\n"
		assert.same({}, Check(source, { own = { "MyAddonDB", "SLASH_MY*" }, allow = { "LibStub" },
			known = { CreateFrame = true, Other = true } }))
		assert.same({ "2: writes the global SLASH_MY1" }, Check(source, { own = { "MyAddonDB" }, allow = { "LibStub", "Other" },
			known = { CreateFrame = true } }))
	end)

	it("reads a TOC's globals, Blizzard's XML frame names and the client's names from the snapshot", function()
		assert.same({ "LintDB", "LintCharDB", "Other", "Lint_OnClick" }, Lint.TocGlobals("## Title: X\n## SavedVariables: LintDB\r\n"
			.. "## SavedVariablesPerCharacter: LintCharDB, Other\n## AddonCompartmentFunc: Lint_OnClick\n"))
		local frames = Lint.XmlFrameNames(".client-source/forever/Interface/AddOns/Blizzard_StaticPopup_Game")
		assert.is_true(frames.StaticPopup1)
		assert.is_nil(frames.StaticPopupTemplate)
		local names = Lint.SnapshotNames({
			functions = { ["C_Map.GetMapInfo"] = {}, UnitHealth = {} },
			lua = { globals = { ["UIParentPanelManager.Show"] = "x" }, builtins = { strsplit = {} }, called = { CreateFrame = "x", [":SetPoint"] = "x" } },
		})
		assert.same({ C_Map = true, UnitHealth = true, UIParentPanelManager = true, strsplit = true, CreateFrame = true,
			Enum = true, Constants = true }, names)
	end)

	it("lints the config's files on --lint and fails on a problem", function()
		local command = Config.Quote(arg[-1] or "luajit")
			.. " wowtest/cli.lua --config spec/fixtures/lint/wut.config.lua --lint 2>&1; echo \"exit=$?\""
		local handle = io.popen(command)
		local output = handle:read("*a")
		handle:close()
		assert.equals("1", output:match("exit=(%d+)%s*$"), output)
		assert.is_not_nil(output:find("spec/fixtures/lint/LintAddon/Core.lua:11: writes the global LeakedState\n"
			.. "spec/fixtures/lint/LintAddon/Core.lua:12: reads the unknown global UnknownHelper\n"
			.. "Lint: 1 files, 2 problems", 1, true), output)
	end)
end)
