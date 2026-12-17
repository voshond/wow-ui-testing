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

-- The last release with the svg backend, for hosts that still select it.
local LAST_SVG_RELEASE = "v0.3.10"

-- wowproof paints quads only (wowproof.quads and wowproof.rasterize), which
-- needs LuaJIT's ffi and FreeType. Without them, or with the removed svg
-- backend selected, Proof.New stops with one error that says why.
local function CheckBackend(wanted)
	if wanted == "svg" then
		error("wowproof: the svg backend is gone since v0.4.0 (" .. LAST_SVG_RELEASE .. " was the last release with it). "
			.. "Remove backend = \"svg\" and WOWPROOF_BACKEND=svg; quads write <name>.png and <name>.quads.txt.", 3)
	end
	if wanted ~= nil and wanted ~= "" and wanted ~= "quads" then
		error("wowproof: unknown backend \"" .. tostring(wanted) .. "\"; the only backend is \"quads\"", 3)
	end
	if not pcall(require, "ffi") then
		error("wowproof: Proof.New needs LuaJIT (its ffi paints the quads), and this runs on " .. _VERSION .. ". Run it with luajit.", 3)
	end
	local ok, problem = pcall(require, "wowproof.glyphs")
	if not ok then
		local reason = tostring(problem):match("^[^\n]*"):gsub(":%s*$", "")
		error("wowproof: Proof.New needs FreeType (libfreetype.so.6) to draw text, and it did not load: " .. reason, 3)
	end
end
Proof.LAST_SVG_RELEASE = LAST_SVG_RELEASE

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
	CheckBackend(options.backend or os.getenv("WOWPROOF_BACKEND"))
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
		cached = false
		if png then
			local width, height = Raster.PngSize(png)
			cached = { png = png, width = width, height = height }
		end
		self.images[key] = cached
	end
	if not cached then return nil end
	return cached.png, cached.width, cached.height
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
	if not crop then return false end
	return { png = crop, width = rect.width, height = rect.height,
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
	return cached.png, cached.width, cached.height, cached.rect, cached.tiles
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
	local scene, info = Paint.Render({
		adapter = self.adapter,
		layout = layout,
		root = region,
		pad = options.pad,
		scale = scale,
		fontFile = function(path) return self:FontFile(path) end,
		debug = options.debug,
		skip = options.skip,
		background = options.background,
		image = function(file) return self:Image(file) end,
		file = function(path) return self:File(path) end,
		atlas = function(name) return self:Atlas(name) end,
		model = function(info) return self.assets.models and self.assets.models(info) end,
	})
	info.layout = layout
	return scene, info
end

function Proof:Snapshot(region, name, options)
	options = options or {}
	local Quads, Rasterize = require("wowproof.quads"), require("wowproof.rasterize")
	local scene, info = self:Render(region, options)
	local scale = options.scale or self.scale
	Raster.MakeDir(self.outDir)
	local base = self.outDir .. "/" .. FileName(name)
	local entry = { name = name, quads = base .. ".quads.txt", width = info.width, height = info.height, regions = info.regions,
		gaps = Tree.Gaps(self.adapter, region, options.skip) }
	if options.tree then
		entry.tree = base .. ".tree.txt"
		Raster.Write(entry.tree, Tree.Render(self.adapter, info.layout, region, { left = info.left, top = info.top, scale = scale },
			options.skip))
	end
	Raster.Write(entry.quads, Quads.Dump(scene))
	entry.png = Rasterize.Png(scene, scale, base .. ".png")
	if not entry.png then error("wowproof: ImageMagick could not write " .. base .. ".png", 2) end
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
