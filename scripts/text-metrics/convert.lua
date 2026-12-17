-- Converts a WutTextMetrics save into spec/fixtures/text/client-<build>.lua.
-- Usage: luajit scripts/text-metrics/convert.lua <SavedVariables/WutTextMetrics.lua> [out dir]
local save, outDir = arg[1], arg[2] or "spec/fixtures/text"
assert(save, "usage: luajit scripts/text-metrics/convert.lua <SavedVariables/WutTextMetrics.lua> [out dir]")
dofile(save)
local db = assert(WutTextMetricsDB, "no WutTextMetricsDB in " .. save)

local function Number(value)
	if type(value) ~= "number" then return tostring(value) end
	return (string.format("%.4f", value):gsub("%.?0+$", ""))
end

local function Quote(text)
	return (string.format("%q", text):gsub("\\\n", "\\n"))
end

local FIELDS = { "width", "unbounded", "height", "lineHeight", "lines", "wrapped", "truncated" }
local BOX_FIELDS = { "width", "height", "wordWrap", "nonSpaceWrap", "maxLines", "spacing" }

local function Row(entry, extra)
	local parts = { "text = " .. Quote(entry.text) }
	for _, field in ipairs(extra or {}) do
		local value = entry["box_" .. field]
		if value ~= nil then parts[#parts + 1] = "box_" .. field .. " = " .. Number(value) end
	end
	for _, field in ipairs(FIELDS) do
		if entry[field] ~= nil then parts[#parts + 1] = field .. " = " .. Number(entry[field]) end
	end
	return "{ " .. table.concat(parts, ", ") .. " }"
end

local out = {
	"-- Recorded in the client by scripts/text-metrics/WutTextMetrics; regenerate with",
	"-- scripts/text-metrics/convert.lua. Sizes are UI units of the font string.",
	"return {",
	string.format("\tversion = %s, build = %s, screen = { %s, %s }, uiParentScale = %s,", Quote(db.version),
		Quote(tostring(db.build)), Number(db.screen[1]), Number(db.screen[2]), Number(db.uiParentScale)),
	"\tscales = {",
}
local scaleKeys = {}
for key in pairs(db.scales) do scaleKeys[#scaleKeys + 1] = key end
table.sort(scaleKeys)
for _, key in ipairs(scaleKeys) do
	local set = db.scales[key]
	out[#out + 1] = string.format("\t\t[%s] = { pixelScale = %s, effectiveScale = %s, fonts = {", Quote(key),
		Number(set.pixelScale), Number(set.effectiveScale))
	local fontKeys = {}
	for font in pairs(set.fonts) do fontKeys[#fontKeys + 1] = font end
	table.sort(fontKeys)
	for _, font in ipairs(fontKeys) do
		out[#out + 1] = string.format("\t\t\t[%s] = {", Quote(font))
		for _, entry in ipairs(set.fonts[font]) do
			out[#out + 1] = string.format("\t\t\t\t{ size = %s, flags = %s, fontHeight = %s, strings = {", Number(entry.size),
				Quote(entry.flags), Number(entry.font[2]))
			for _, row in ipairs(entry.strings) do out[#out + 1] = "\t\t\t\t\t" .. Row(row) .. "," end
			out[#out + 1] = "\t\t\t\t}, boxes = {"
			for _, row in ipairs(entry.boxes or {}) do out[#out + 1] = "\t\t\t\t\t" .. Row(row, BOX_FIELDS) .. "," end
			out[#out + 1] = "\t\t\t\t} },"
		end
		out[#out + 1] = "\t\t\t},"
	end
	out[#out + 1] = "\t\t} },"
end
out[#out + 1] = "\t},"
out[#out + 1] = "}"

os.execute("mkdir -p " .. outDir)
local file = string.format("%s/client-%s.lua", outDir, db.version .. "." .. tostring(db.build))
local handle = assert(io.open(file, "w"))
handle:write(table.concat(out, "\n"), "\n")
handle:close()
print(file)
