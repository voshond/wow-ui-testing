local Times = require("wowtest.times")

describe("wowtest timings", function()
	it("keeps the timings next to the config", function()
		assert.equals("tests/.wowtest-times.lua", Times.Path("tests/wut.config.lua"))
		assert.equals("./.wowtest-times.lua", Times.Path("wut.config.lua"))
	end)

	it("saves each run's seconds over the earlier ones and loads them back", function()
		local path = os.tmpname()
		os.remove(path)
		assert.same({}, Times.Load(path))
		Times.Save(path, { { file = "a_spec.lua", seconds = 1.5 }, { file = "b_spec.lua", seconds = 0.25 } })
		Times.Save(path, { { file = "a_spec.lua", seconds = 2 } })
		assert.same({ ["a_spec.lua"] = 2, ["b_spec.lua"] = 0.25 }, Times.Load(path))
		os.remove(path)
	end)

	it("starts untimed files first, largest first, then the slowest timed ones", function()
		local entries = {
			{ key = "fast", size = 900 }, { key = "slow", size = 10 }, { key = "new small", size = 5 }, { key = "new big", size = 50 },
		}
		local keys = {}
		for _, entry in ipairs(Times.Order(entries, { fast = 0.1, slow = 9 })) do keys[#keys + 1] = entry.key end
		assert.same({ "new big", "new small", "slow", "fast" }, keys)
	end)
end)
