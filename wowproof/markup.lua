-- The client's text escapes: |c colour codes, |r, |n and the |T and |A inline
-- icons. Plain Lua 5.1: wowmock and both paint backends parse text with it.
local Markup = {}

local function Fields(body)
	local fields = {}
	for field in (body .. ":"):gmatch("([^:]*):") do fields[#fields + 1] = field end
	return fields
end

local function Positive(value)
	value = tonumber(value)
	if value and value > 0 then return value end
	return nil
end

function Markup.InlineTexture(body)
	local fields = Fields(body)
	if fields[1] == "" then return nil end
	local icon = {
		texture = { file = fields[1] },
		height = Positive(fields[2]),
		width = Positive(fields[3]),
		x = tonumber(fields[4]) or 0,
		y = tonumber(fields[5]) or 0,
	}
	local fileWidth, fileHeight = Positive(fields[6]), Positive(fields[7])
	local left, right, top, bottom = tonumber(fields[8]), tonumber(fields[9]), tonumber(fields[10]), tonumber(fields[11])
	if fileWidth and fileHeight and left and right and top and bottom then
		icon.texture.texCoords = { left / fileWidth, right / fileWidth, top / fileHeight, bottom / fileHeight }
	end
	local red, green, blue = tonumber(fields[12]), tonumber(fields[13]), tonumber(fields[14])
	if red and green and blue then icon.texture.vertexColor = { red / 255, green / 255, blue / 255, 1 } end
	return icon
end

function Markup.InlineAtlas(body)
	local fields = Fields((body:gsub("^:", "")))
	if fields[1] == "" then return nil end
	return {
		texture = { atlas = fields[1] },
		height = Positive(fields[2]),
		width = Positive(fields[3]),
		x = tonumber(fields[4]) or 0,
		y = tonumber(fields[5]) or 0,
	}
end

local function HexColor(code)
	return {
		tonumber(code:sub(3, 4), 16) / 255,
		tonumber(code:sub(5, 6), 16) / 255,
		tonumber(code:sub(7, 8), 16) / 255,
		tonumber(code:sub(1, 2), 16) / 255,
	}
end

-- { text, color } runs and { icon = ... } entries, with |n turned into "\n".
function Markup.Segments(text, baseColor)
	local segments, color, run, position = {}, baseColor, {}, 1
	local function Flush()
		local joined = table.concat(run)
		if joined ~= "" then segments[#segments + 1] = { joined, color } end
		run = {}
	end
	text = text:gsub("|n", "\n")
	while position <= #text do
		local stop = text:find("|[cTAr]", position) or #text + 1
		run[#run + 1] = text:sub(position, stop - 1)
		if stop > #text then break end
		local code = text:match("^|c(%x%x%x%x%x%x%x%x)", stop)
		local textureBody = text:match("^|T(.-)|t", stop)
		local atlasBody = text:match("^|A(.-)|a", stop)
		if code then
			Flush()
			color = HexColor(code)
			position = stop + 10
		elseif text:sub(stop, stop + 1) == "|r" then
			Flush()
			color = baseColor
			position = stop + 2
		elseif textureBody or atlasBody then
			Flush()
			local icon = textureBody and Markup.InlineTexture(textureBody) or atlasBody and Markup.InlineAtlas(atlasBody)
			if icon then segments[#segments + 1] = { icon = icon } end
			position = stop + (textureBody or atlasBody):len() + 4
		else
			run[#run + 1] = "|"
			position = stop + 1
		end
	end
	Flush()
	return segments
end

return Markup
