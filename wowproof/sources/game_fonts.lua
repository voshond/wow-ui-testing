-- Game font paths (Fonts\FRIZQT__.TTF) to the client's own .ttf files, fetched
-- once through wago.tools' CASC download and cached under <dir>/fonts-<build>/.
-- Blizzard's fonts are not ours to commit: keep the cache out of version control.
local Raster = require("wowproof.raster")

local DEFAULT_URL = "https://wago.tools/api/casc/%d?version=%s"

-- File data IDs of the client's fonts folder (wago.tools listfile).
local FILES = {
	["2002.ttf"] = 615966,
	["2002b.ttf"] = 615968,
	["arhei.ttf"] = 615964,
	["arheiuhk_bd.ttf"] = 2888293,
	["arialn.ttf"] = 615958,
	["arkai_c.ttf"] = 615970,
	["arkai_t.ttf"] = 615974,
	["bhei00m.ttf"] = 615969,
	["bhei01b.ttf"] = 615977,
	["bkai00m.ttf"] = 615965,
	["blei00d.ttf"] = 615963,
	["frizqt__.ttf"] = 615960,
	["frizqt___cyr.ttf"] = 615971,
	["k_damage.ttf"] = 615975,
	["k_pagetext.ttf"] = 615972,
	["morpheus.ttf"] = 615962,
	["morpheus_cyr.ttf"] = 615976,
	["nim_____.ttf"] = 615967,
	["skurri.ttf"] = 615961,
	["skurri_cyr.ttf"] = 615973,
}

-- The file name a game font path names, lowercased, when it is in Fonts\.
local function FontName(path)
	if type(path) ~= "string" then return nil end
	local name = path:gsub("/", "\\"):lower():match("^fonts\\([^\\]+)$")
	return name and FILES[name] and name or nil
end

local GameFonts = {}
GameFonts.FILES = FILES
GameFonts.FontName = FontName

function GameFonts.New(options)
	options = options or {}
	local build = options.build or error("wowproof: pin the font source to a client build (build)", 2)
	local dir = (options.dir or ".proof-art") .. "/fonts-" .. build
	local fetch = options.fetch ~= false
	local url = options.url or DEFAULT_URL
	local tried = {}

	return function(path)
		local name = FontName(path)
		if not name then return nil end
		local cached = dir .. "/" .. name
		if Raster.Exists(cached) then return cached end
		if not fetch or tried[name] or not Raster.Has("curl") then return nil end
		tried[name] = true
		if not Raster.Download(string.format(url, FILES[name], build), cached) then return nil end
		return cached
	end
end

-- The build clientdata/forever.json pins, next to this library.
function GameFonts.PinnedBuild()
	local source = debug.getinfo(1, "S").source
	local root = source:match("^@(.*)/wowproof/sources/[^/]+$") or "."
	local pin = Raster.Read(root .. "/clientdata/forever.json")
	return pin and pin:match('"build"%s*:%s*"([^"]+)"')
end

local default
-- One shared source for the pinned build, cached in .proof-art like the art.
-- WOWPROOF_FONTS_FETCH=0 keeps it to the cache.
function GameFonts.Default()
	if default == nil then
		local build = GameFonts.PinnedBuild()
		default = build and GameFonts.New({ build = build, fetch = os.getenv("WOWPROOF_FONTS_FETCH") ~= "0" }) or false
	end
	return default or nil
end

return setmetatable(GameFonts, { __call = function(_, options) return GameFonts.New(options) end })
