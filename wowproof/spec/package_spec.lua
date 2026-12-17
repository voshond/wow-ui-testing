local Proof = require("wowproof")
local Raster = require("wowproof.raster")
local MockState = require("wowproof.adapters.mock_state")
local FakeScene = require("wowproof.spec.fake_scene")

local FORBIDDEN = { "%f[%w_]ns" .. "%.", "tests" .. "/" }
local ADDONS = { "unit" .. "frames", "unit" .. "-frames", "magic" .. "map", "social" .. "ite" }

local function PackageFiles()
	local files = {}
	local handle = io.popen("find wowproof -type f")
	for file in handle:lines() do files[#files + 1] = file end
	handle:close()
	return files
end

describe("wowproof package", function()
	it("knows nothing about the addons that use it", function()
		for _, file in ipairs(PackageFiles()) do
			local content = Raster.Read(file)
			for _, pattern in ipairs(FORBIDDEN) do
				assert.is_nil(content:find(pattern), file .. " mentions " .. pattern)
			end
			for _, name in ipairs(ADDONS) do
				assert.is_nil(content:lower():find(name, 1, true), file .. " names the addon " .. name)
			end
		end
	end)

	it("writes snapshots and a contact sheet", function()
		local dir = io.popen("mktemp -d"):read("*l")
		local scene = FakeScene.New()
		local frame = scene.Node("Frame", scene.screen, { width = 20, height = 10, points = { { point = "CENTER" } } })
		scene.Node("Texture", frame, { points = { { all = true } }, texture = { color = { 1, 1, 1, 1 } } })
		local proof = Proof.New({ adapter = scene.adapter, outDir = dir, title = "Fake" })
		local entry = proof:Snapshot(frame, "white box")
		proof:Fail("broken", "boom <here>")
		local sheet = Raster.Read(proof:Sheet())
		assert.equals(dir .. "/white-box.quads.txt", entry.quads)
		assert.equals(dir .. "/white-box.png", entry.png)
		assert.is_true(Raster.Exists(entry.quads))
		assert.is_true(Raster.Exists(entry.png))
		assert.is_not_nil(sheet:find("1 snapshots, 1 failed", 1, true))
		assert.is_not_nil(sheet:find("boom &lt;here&gt;", 1, true))
		os.execute("rm -rf " .. Raster.Quote(dir))
	end)

	-- The error Proof.New raises, with package.loaded and package.preload
	-- swapped as `modules` gives them ({ name = loader or false }) and
	-- os.getenv returning `env`'s values.
	local function NewError(options, modules, env)
		local saved, getenv = {}, os.getenv
		modules = modules or {}
		modules.wowproof = false
		for name, loader in pairs(modules) do
			saved[name] = { loaded = package.loaded[name], preload = package.preload[name] }
			package.loaded[name], package.preload[name] = nil, loader or nil
		end
		os.getenv = function(name) if env and env[name] ~= nil then return env[name] end return getenv(name) end
		local ok, problem = pcall(function()
			options.adapter = FakeScene.New().adapter
			return require("wowproof").New(options)
		end)
		os.getenv = getenv
		for name, entry in pairs(saved) do package.loaded[name], package.preload[name] = entry.loaded, entry.preload end
		assert.is_false(ok, "Proof.New did not fail")
		return tostring(problem)
	end

	it("refuses the removed svg backend and names the last release with it", function()
		for _, problem in ipairs({ NewError({ backend = "svg" }), NewError({}, nil, { WOWPROOF_BACKEND = "svg" }) }) do
			assert.is_not_nil(problem:find("the svg backend is gone since v0.4.0 (" .. Proof.LAST_SVG_RELEASE
				.. " was the last release with it)", 1, true), problem)
			assert.is_not_nil(problem:find('Remove backend = "svg" and WOWPROOF_BACKEND=svg', 1, true), problem)
		end
		assert.equals("v0.3.10", Proof.LAST_SVG_RELEASE)
		local unknown = NewError({ backend = "canvas" })
		assert.is_not_nil(unknown:find('unknown backend "canvas"', 1, true), unknown)
	end)

	it("fails without LuaJIT or FreeType instead of falling back", function()
		local noJit = NewError({}, { ffi = function() error("module 'ffi' not found") end, ["wowproof.glyphs"] = false })
		assert.is_not_nil(noJit:find("Proof.New needs LuaJIT", 1, true), noJit)
		local noFreeType = NewError({}, {
			["wowproof.glyphs"] = function() error("libfreetype.so.6: cannot open shared object file") end,
		})
		assert.is_not_nil(noFreeType:find("Proof.New needs FreeType (libfreetype.so.6)", 1, true), noFreeType)
		assert.is_not_nil(noFreeType:find("libfreetype.so.6: cannot open shared object file", 1, true), noFreeType)
	end)

	it("reads the __state widget model through the mock_state adapter", function()
		local secret = {}
		local function Secret(value) return setmetatable({ value = value }, secret) end
		local function Object(kind, parent, state)
			state.parent, state.kids, state.points = parent, {}, state.points or {}
			local object = { __type = kind, __state = state, __calls = {} }
			if parent then parent.__state.kids[object] = true end
			return object
		end
		local root = Object("Frame", nil, {})
		local bar = Object("StatusBar", root, { min = 0, max = Secret(10), value = Secret(4), shown = true })
		bar.__state.fill = Object("Texture", bar, { vertexColor = { 1, 0, 0, 1 } })
		local text = Object("FontString", bar, { text = Secret("40%"), fontObject = "Font" })
		text.__calls[1] = { "SetJustifyH", "RIGHT" }
		local font = Object("Font", nil, { font = { "F.ttf", 11, "OUTLINE" } })
		local registry = { root, bar, bar.__state.fill, text, font }
		local adapter = MockState({
			isSecret = function(value) return getmetatable(value) == secret end,
			reveal = function(value) return value.value end,
			objects = function() return registry end,
			globals = { Font = font },
		})
		bar.__calls[1] = { "SetClipsChildren", true }
		assert.same({ bar.__state.fill, text }, adapter.Children(bar))
		assert.equals(bar, adapter.FillOf(bar.__state.fill))
		assert.is_nil(adapter.FillOf(text))
		assert.is_true(adapter.ClipsChildren(bar))
		assert.is_false(adapter.ClipsChildren(root))
		assert.same({ min = 0, max = 10, value = 4, reverse = false, rotatesTexture = false, color = { 1, 0, 0, 1 } }, adapter.Bar(bar))
		local icon = Object("Texture", root, { atlas = "Some-Atlas", texture = "atlas:Some-Atlas" })
		registry[#registry + 1] = icon
		assert.equals("Some-Atlas", adapter.Texture(icon).atlas)
		assert.is_nil(adapter.Texture(icon).file)
		icon.__state.texture = "Interface\\Other"
		assert.is_nil(adapter.Texture(icon).atlas)
		assert.equals("Interface\\Other", adapter.Texture(icon).file)
		local info = adapter.Text(text)
		assert.equals("40%", info.text)
		assert.equals(11, info.size)
		assert.equals("RIGHT", info.justifyH)
		assert.equals(4, adapter.Order(text))
	end)

	it("replays model calls through the mock_state adapter", function()
		local secret = {}
		local function Secret(value) return setmetatable({ value = value }, secret) end
		local model = { __type = "PlayerModel", __state = { kids = {} }, __calls = {} }
		local adapter = MockState({
			isSecret = function(value) return getmetatable(value) == secret end,
			reveal = function(value) return value.value end,
		})
		assert.same({ zoom = 0, desaturation = 0, modelAlpha = 1 }, adapter.Model(model))
		model.__calls = {
			{ "SetModel", "Interface\\Buttons\\TalkToMeQuestionMark.m2" }, { "SetPortraitZoom", 0 },
			{ "ClearModel" }, { "SetUnit", "target" }, { "SetPortraitZoom", 1 }, { "SetDesaturation", Secret(0.5) },
		}
		model.__state.modelAlpha = Secret(0.4)
		assert.same({ unit = "target", zoom = 1, desaturation = 0.5, modelAlpha = 0.4 }, adapter.Model(model))
		model.__calls[#model.__calls + 1] = { "SetDisplayInfo", 1234 }
		assert.same({ displayId = 1234, zoom = 1, desaturation = 0.5, modelAlpha = 0.4 }, adapter.Model(model))
		model.__calls[#model.__calls + 1] = { "ClearModel" }
		assert.is_nil(adapter.Model(model).displayId)
		assert.is_nil(adapter.Model({ __type = "Frame", __state = {}, __calls = {} }))
	end)
end)
