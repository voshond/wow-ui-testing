local Raster = require("wowproof.raster")

-- A plain-text PPM image of one colour, w x h.
local function WriteImage(path, width, height, red)
	local pixels = {}
	for i = 1, width * height do pixels[i] = red .. " 0 0" end
	Raster.Write(path, ("P3\n%d %d\n255\n%s\n"):format(width, height, table.concat(pixels, " ")))
end

describe("wowproof's texture cache", function()
	local dir
	before_each(function()
		dir = os.tmpname()
		os.remove(dir)
		Raster.MakeDir(dir)
		Raster.ResetStamps()
	end)
	after_each(function() os.execute("rm -rf '" .. dir .. "'") end)

	it("converts a texture replaced in place again instead of reusing the old PNG", function()
		if not Raster.ImageTool() then return end -- ImageMagick missing: nothing converts
		local file = dir .. "/Art.ppm"
		WriteImage(file, 2, 2, 255)
		local first = Raster.ToPng(file, dir .. "/cache")
		assert.is_not_nil(first)
		assert.equals(first, Raster.ToPng(file, dir .. "/cache"), "an unchanged texture reuses its PNG")
		WriteImage(file, 4, 4, 10)
		Raster.ResetStamps()
		local second = Raster.ToPng(file, dir .. "/cache")
		assert.is_not_nil(second)
		assert.is_true(first ~= second)
		assert.is_true(Raster.Read(first) ~= Raster.Read(second))
	end)
end)
