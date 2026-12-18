local Raster = {}

local function Quote(text)
	return "'" .. tostring(text):gsub("'", "'\\''") .. "'"
end
Raster.Quote = Quote

local function Run(command)
	local result = os.execute(command)
	return result == 0 or result == true
end
Raster.Run = Run

local tools = {}
function Raster.Has(tool)
	if tools[tool] == nil then tools[tool] = Run("command -v " .. Quote(tool) .. " >/dev/null 2>&1") end
	return tools[tool]
end

function Raster.MakeDir(dir)
	if not Run("mkdir -p " .. Quote(dir)) then error("wowproof: can't create " .. dir, 2) end
end

function Raster.Exists(file)
	local handle = io.open(file, "rb")
	if not handle then return false end
	handle:close()
	return true
end

function Raster.Write(file, content)
	local handle = assert(io.open(file, "wb"))
	handle:write(content)
	handle:close()
end

function Raster.Read(file)
	local handle = io.open(file, "rb")
	if not handle then return nil end
	local content = handle:read("*a")
	handle:close()
	return content
end

local function CacheName(file)
	return (file:gsub("[^%w%-_.]+", "_")) .. ".png"
end

-- The start of a file's sha256: part of a cached conversion's name, so a
-- texture replaced in place (a library bump) never reuses the old PNG, and the
-- name stays the same for the same content on every machine.
local stamps = {}
function Raster.Stamp(file)
	if stamps[file] == nil then
		local handle = io.popen("sha256sum " .. Quote(file) .. " 2>/dev/null")
		local line = handle and handle:read("*l")
		if handle then handle:close() end
		stamps[file] = line and line:match("^(%x%x%x%x%x%x%x%x%x%x%x%x)") or false
	end
	return stamps[file] or nil
end

-- Forgets the stamps, for a process that renders again after files change.
function Raster.ResetStamps() stamps = {} end

function Raster.ImageTool()
	if Raster.Has("magick") then return "magick" end
	if Raster.Has("convert") then return "convert" end
	return nil
end

-- ImageMagick stamps PNGs with tIME and date:create/modify/timestamp text
-- chunks; leaving them out keeps inlined images byte-reproducible.
local PNG_OUTPUT = "-define png:exclude-chunks=date,time"
Raster.PNG_OUTPUT = PNG_OUTPUT

local function StripWrite(target)
	local data = Raster.Read(target)
	if data then Raster.Write(target, Raster.StripPng(data)) end
end

function Raster.ToPng(file, cacheDir)
	if file:lower():match("%.png$") then return Raster.Exists(file) and file or nil end
	local tool = Raster.ImageTool()
	if not tool or not Raster.Exists(file) then return nil end
	Raster.MakeDir(cacheDir)
	local target = cacheDir .. "/" .. CacheName(file .. "@" .. (Raster.Stamp(file) or "0"))
	if Raster.Exists(target) then return target end
	if not Run(string.format("%s %s %s %s >/dev/null 2>&1", tool, Quote(file), PNG_OUTPUT, Quote(target))) then
		return nil
	end
	StripWrite(target)
	return target
end

function Raster.RawToPng(rgba, width, height, target)
	local tool = Raster.ImageTool()
	if not tool then return nil end
	local raw = target .. ".rgba"
	Raster.Write(raw, rgba)
	local ok = Run(string.format("%s -size %dx%d -depth 8 %s %s %s >/dev/null 2>&1",
		tool, width, height, Quote("rgba:" .. raw), PNG_OUTPUT, Quote(target)))
	os.remove(raw)
	if not ok then return nil end
	StripWrite(target)
	return target
end

function Raster.Crop(png, rect, cacheDir)
	local tool = Raster.ImageTool()
	if not tool or not Raster.Exists(png) then return nil end
	Raster.MakeDir(cacheDir)
	local geometry = string.format("%dx%d+%d+%d", rect.width, rect.height, rect.left, rect.top)
	local target = cacheDir .. "/" .. CacheName(png .. "@" .. geometry)
	if Raster.Exists(target) then return target end
	if not Run(string.format("%s %s -crop %s +repage %s %s >/dev/null 2>&1", tool, Quote(png), geometry, PNG_OUTPUT,
		Quote(target))) then
		return nil
	end
	StripWrite(target)
	return target
end

local function NonEmpty(file)
	local handle = io.open(file, "rb")
	if not handle then return false end
	local size = handle:seek("end")
	handle:close()
	return size > 0
end
Raster.NonEmpty = NonEmpty

function Raster.Download(url, target, headers)
	Raster.MakeDir(target:match("^(.*)/[^/]+$") or ".")
	local partial = target .. ".part"
	local curl = io.popen("curl -fsSL --retry 2 --max-time 60 -H @- -o " .. Quote(partial) .. " " .. Quote(url) .. " 2>/dev/null", "w")
	curl:write(table.concat(headers or { "User-Agent: wowproof" }, "\n"), "\n")
	curl:close()
	if not NonEmpty(partial) then
		os.remove(partial)
		return false
	end
	os.rename(partial, target)
	return true
end

local function UInt32(data, offset)
	local a, b, c, d = data:byte(offset, offset + 3)
	return ((a * 256 + b) * 256 + c) * 256 + d
end

function Raster.PngSize(png)
	local data = Raster.Read(png)
	if not data or #data < 24 or data:sub(13, 16) ~= "IHDR" then return nil end
	return UInt32(data, 17), UInt32(data, 21)
end

local PNG_SIG = "\137PNG\r\n\26\n"
-- tRNS is ancillary but holds an indexed PNG's alpha; dropping it makes the image opaque.
local PNG_KEEP = { IHDR = true, PLTE = true, tRNS = true, IDAT = true, IEND = true }

function Raster.StripPng(data)
	if not data or #data < 8 or data:sub(1, 8) ~= PNG_SIG then return data end
	local out = { PNG_SIG }
	local pos = 9
	while pos + 11 <= #data do
		local len = UInt32(data, pos)
		local typ = data:sub(pos + 4, pos + 7)
		if PNG_KEEP[typ] then out[#out + 1] = data:sub(pos, pos + 11 + len) end
		pos = pos + 12 + len
	end
	return table.concat(out)
end

return Raster
