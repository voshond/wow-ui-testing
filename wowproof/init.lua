local Scene = require("wowproof.scene")
local Layout = require("wowproof.layout")
local Paint = require("wowproof.paint")
local Raster = require("wowproof.raster")
local Sheet = require("wowproof.sheet")
local Tree = require("wowproof.tree")
local GameFonts = require("wowproof.sources.game_fonts")
local AddonFiles = require("wowproof.sources.addon_files")

local Proof = {}
Proof.__index = Proof
Proof.Scene, Proof.Layout, Proof.Paint, Proof.Raster, Proof.Sheet, Proof.Tree = Scene, Layout, Paint, Raster, Sheet, Tree

local warnedFallback = false

-- "quads" (wowproof.quads and wowproof.rasterize) needs LuaJIT's ffi and
-- FreeType; without them the proof falls back to "svg" (rsvg-convert) and
-- warns once per process.
local function Backend(wanted)
	if wanted ~= "quads" then return wanted end
	local ok, problem = pcall(require, "wowproof.glyphs")
	if ok then return wanted end
	if not warnedFallback then
		warnedFallback = true
		local reason = tostring(problem):match("^[^\n]*"):gsub(":%s*$", "")
		io.stderr:write("wowproof: the quad backend needs LuaJIT and FreeType (libfreetype.so.6), so this run uses the svg backend: "
			.. reason .. "\n")
	end
	return "svg"
end

-- The client's screen is 768 UI units high at scale 1. A display of
-- { width, height } device pixels gives the screen in UI units and the
-- device pixels per unit the snapshot draws (and snaps textures) at.
local CLIENT_HEIGHT = 768

local function Display(display)
	if not display then return nil, nil end
	local pixels = display.height / CLIENT_HEIGHT
	return { width = display.width / pixels, height = CLIENT_HEIGHT }, pixels
end
Proof.CLIENT_HEIGHT = CLIENT_HEIGHT

function Proof.New(options)
	options = options or {}
	local assets = options.assets or {}
	local outDir = options.outDir or ".proof"
	local screen, pixels = Display(options.display)
	return setmetatable({
		adapter = Scene.Validate(options.adapter),
		assets = assets,
		outDir = outDir,
		cacheDir = outDir .. "/.cache",
		screen = options.screen or screen,
		scale = options.scale or pixels or 2,
		png = options.png ~= false,
		title = options.title or "UI proof",
		settle = options.settle,
		-- "quads" (default) or "svg" (rsvg-convert, removed in the next minor release).
		backend = Backend(options.backend or os.getenv("WOWPROOF_BACKEND") or "quads"),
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
			cached = { uri = uri, png = png, width = width, height = height }
		end
		self.images[key] = cached
	end
	if not cached then return nil end
	return self.backend == "quads" and cached.png or cached.uri, cached.width, cached.height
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
	return { uri = uri, png = crop, width = rect.width, height = rect.height,
		rect = { left = info.left, right = info.right, top = info.top, bottom = info.bottom },
		tiles = { h = info.tilesH == true, v = info.tilesV == true } }
end

function Proof:Atlas(name)
	local cached = self.atlases[name]
	if cached == nil then
		cached = LoadAtlas(self, name) or false
		self.atlases[name] = cached
	end
	if not cached then return nil end
	return self.backend == "quads" and cached.png or cached.uri, cached.width, cached.height, cached.rect, cached.tiles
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

local WEIGHT_NAMES = { [300] = "light", [400] = "regular", [500] = "medium", [700] = "bold" }

local function FontFiles(dirs)
	local files = {}
	for _, dir in ipairs(dirs or {}) do
		local pipe = io.popen("ls " .. Raster.Quote(dir) .. " 2>/dev/null")
		for name in pipe:lines() do
			if name:lower():match("%.[ot]tf$") then files[#files + 1] = dir .. "/" .. name end
		end
		pipe:close()
	end
	return files
end

-- The .ttf file for a font path: same file name in fonts.dirs, else the file
-- an addon ships (Interface\AddOns\<addon>\..., wowproof.sources.addon_files),
-- else the client's own file through fonts.source (default: the game font
-- source for the pinned build), else the file whose name carries the family
-- and weight the host maps it to.
function Proof:FontFile(path)
	local fonts = self.assets.fonts or {}
	self.fontFiles = self.fontFiles or FontFiles(fonts.dirs)
	local base = type(path) == "string" and path:match("([^\\/]+)$")
	for _, file in ipairs(self.fontFiles) do
		if base and file:match("([^/]+)$"):lower() == base:lower() then return file end
	end
	local shipped = AddonFiles.Resolve(path)
	if shipped then return shipped end
	local source = fonts.source or GameFonts.Default()
	local real = source and source(path)
	if real then return real end
	if not self.assets.fonts then return nil end
	local family, weight = self:Font(path)
	local wanted = family and family:gsub("%s+", ""):lower()
	local weightName = WEIGHT_NAMES[weight or 400]
	for _, file in ipairs(self.fontFiles) do
		local name = file:match("([^/]+)$"):lower()
		if wanted and name:find(wanted, 1, true) and name:find(weightName, 1, true) then return file end
	end
	return self.fontFiles[1]
end

-- Intrinsic text size for the layout, through wowproof.text at the device
-- pixel size the snapshot draws at. Nil without LuaJIT or a font file.
function Proof:Measurer(scale)
	local ok, Text = pcall(require, "wowproof.text")
	if not ok then return nil end
	return function(region, text, effective, width)
		local path = self:FontFile(text.font)
		local layout = path and Text.Layout({
			text = text.text, file = path, height = text.size or 12, scale = scale * effective, width = width,
			wordWrap = text.wordWrap, nonSpaceWrap = text.nonSpaceWrap, spacing = text.spacing, maxLines = text.maxLines,
		})
		if layout then return layout.width, layout.height end
	end
end

local function FileName(name)
	return (name:gsub("[^%w%-_]+", "-"))
end

function Proof:Render(region, options)
	options = options or {}
	local scale = options.scale or self.scale
	local layout = Layout.New(self.adapter, self.screen, { measure = self:Measurer(scale) })
	if self.adapter.Settle then self.adapter.Settle(layout, region) end
	if self.settle then self.settle(layout, region) end
	local svg, info = Paint.Render({
		adapter = self.adapter,
		layout = layout,
		root = region,
		pad = options.pad,
		scale = scale,
		context = self.backend == "quads" and require("wowproof.quads").Context or nil,
		fontFile = function(path) return self:FontFile(path) end,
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
	local quads = self.backend == "quads"
	if options.tree then
		entry.tree = base .. ".tree.txt"
		local view = { left = info.left, top = info.top, scale = (quads or self.png) and (options.scale or self.scale) or 1 }
		Raster.Write(entry.tree, Tree.Render(self.adapter, info.layout, region, view))
	end
	if quads then
		local Quads, Rasterize = require("wowproof.quads"), require("wowproof.rasterize")
		entry.svg = base .. ".quads.txt"
		Raster.Write(entry.svg, Quads.Dump(svg))
		entry.png = Rasterize.Png(svg, options.scale or self.scale, base .. ".png")
		if not entry.png then error("wowproof: ImageMagick could not write " .. base .. ".png", 2) end
		self.entries[#self.entries + 1] = entry
		return entry
	end
	Raster.Write(entry.svg, svg)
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
