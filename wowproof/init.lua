local Scene = require("wowproof.scene")
local Layout = require("wowproof.layout")
local Paint = require("wowproof.paint")
local Raster = require("wowproof.raster")
local Sheet = require("wowproof.sheet")
local Tree = require("wowproof.tree")

local Proof = {}
Proof.__index = Proof
Proof.Scene, Proof.Layout, Proof.Paint, Proof.Raster, Proof.Sheet, Proof.Tree = Scene, Layout, Paint, Raster, Sheet, Tree

function Proof.New(options)
	options = options or {}
	local assets = options.assets or {}
	local outDir = options.outDir or ".proof"
	return setmetatable({
		adapter = Scene.Validate(options.adapter),
		assets = assets,
		outDir = outDir,
		cacheDir = outDir .. "/.cache",
		screen = options.screen,
		scale = options.scale or 2,
		png = options.png ~= false,
		title = options.title or "UI proof",
		settle = options.settle,
		entries = {},
		images = {},
		atlases = {},
	}, Proof)
end

local function LoadImage(self, key, locate)
	local cached = self.images[key]
	if cached == nil then
		local localFile = locate()
		local png = localFile and Raster.ToPng(localFile, self.cacheDir)
		local uri = png and Raster.DataUri(png)
		cached = false
		if uri then
			local width, height = Raster.PngSize(png)
			cached = { uri = uri, width = width, height = height }
		end
		self.images[key] = cached
	end
	if not cached then return nil end
	return cached.uri, cached.width, cached.height
end

function Proof:Image(file)
	return LoadImage(self, file, function()
		local resolve = self.assets.textures
		return resolve and resolve(file)
	end)
end

function Proof:File(path)
	return LoadImage(self, "path:" .. path, function() return path end)
end

local function Pixel(value, size)
	return math.floor(value * size + 0.5)
end

local function LoadAtlas(self, name)
	local resolve, textures = self.assets.atlases, self.assets.textures
	local info = resolve and textures and resolve(name)
	local file = info and textures(info.file)
	local png = file and Raster.ToPng(file, self.cacheDir)
	if not png then return false end
	local width, height = Raster.PngSize(png)
	if not width then return false end
	local left, top = Pixel(info.left, width), Pixel(info.top, height)
	local rect = { left = left, top = top, width = Pixel(info.right, width) - left, height = Pixel(info.bottom, height) - top }
	if rect.width <= 0 or rect.height <= 0 then return false end
	local crop = Raster.Crop(png, rect, self.cacheDir)
	local uri = crop and Raster.DataUri(crop)
	if not uri then return false end
	return { uri = uri, width = rect.width, height = rect.height,
		rect = { left = info.left, right = info.right, top = info.top, bottom = info.bottom } }
end

function Proof:Atlas(name)
	local cached = self.atlases[name]
	if cached == nil then
		cached = LoadAtlas(self, name) or false
		self.atlases[name] = cached
	end
	if not cached then return nil end
	return cached.uri, cached.width, cached.height, cached.rect
end

function Proof:Font(file)
	local fonts = self.assets.fonts
	if not fonts then return nil end
	if fonts.family then
		local family, weight = fonts.family(file)
		if family then return family, weight end
	end
	return fonts.default, fonts.defaultWeight
end

local function FileName(name)
	return (name:gsub("[^%w%-_]+", "-"))
end

function Proof:Render(region, options)
	options = options or {}
	local layout = Layout.New(self.adapter, self.screen)
	if self.settle then self.settle(layout, region) end
	local svg, info = Paint.Render({
		adapter = self.adapter,
		layout = layout,
		root = region,
		pad = options.pad,
		debug = options.debug,
		background = options.background,
		image = function(file) return self:Image(file) end,
		file = function(path) return self:File(path) end,
		atlas = function(name) return self:Atlas(name) end,
		font = function(file) return self:Font(file) end,
		model = function(info) return self.assets.models and self.assets.models(info) end,
	})
	info.layout = layout
	return svg, info
end

function Proof:Snapshot(region, name, options)
	options = options or {}
	local svg, info = self:Render(region, options)
	Raster.MakeDir(self.outDir)
	local base = self.outDir .. "/" .. FileName(name)
	local entry = { name = name, svg = base .. ".svg", width = info.width, height = info.height, regions = info.regions,
		gaps = Tree.Gaps(self.adapter, region) }
	Raster.Write(entry.svg, svg)
	if options.tree then
		entry.tree = base .. ".tree.txt"
		local view = { left = info.left, top = info.top, scale = self.png and (options.scale or self.scale) or 1 }
		Raster.Write(entry.tree, Tree.Render(self.adapter, info.layout, region, view))
	end
	if self.png then
		local fonts = self.assets.fonts and self.assets.fonts.dirs
		self.fontConfig = self.fontConfig or Raster.FontConfig(fonts, self.cacheDir)
		if Raster.Has("rsvg-convert") then
			entry.png = Raster.SvgToPng(entry.svg, base .. ".png", options.scale or self.scale, self.fontConfig)
			if not entry.png then
				os.remove(base .. ".png")
				error("wowproof: rsvg-convert could not render " .. entry.svg, 2)
			end
		end
	end
	self.entries[#self.entries + 1] = entry
	return entry
end

function Proof:Fail(name, message)
	local entry = { name = name, error = tostring(message) }
	self.entries[#self.entries + 1] = entry
	return entry
end

function Proof:Sheet()
	Raster.MakeDir(self.outDir)
	local file = self.outDir .. "/index.html"
	Raster.Write(file, Sheet.Render(self.title, self.entries))
	return file
end

return Proof
