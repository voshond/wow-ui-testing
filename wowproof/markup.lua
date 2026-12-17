-- The client's text escapes: |c and |cn colour codes, |r, |n, ||, the |4
-- plural, |H links, |K strings and the |T and |A inline icons. Plain Lua 5.1: wowmock and both paint backends parse text with it.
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

-- |4singular:plural; picks a form by the last number before it, like the client.
local function Plural(body, before)
	local forms = Fields(body)
	local number = tonumber(before:match("(%d+)%D*$"))
	if number == 1 then return forms[1] end
	return forms[2] or forms[1]
end

-- { text, color } runs and { icon = ... } entries, with |n turned into "\n"
-- and || into a bar. namedColor(name) -> { r, g, b, a } resolves |cnNAME: codes;
-- without it they keep the current colour. |H links show their text, and |K
-- strings (Battle.net names the client fills in) show their body.
function Markup.Segments(text, baseColor, namedColor)
	local segments, color, run, position = {}, baseColor, {}, 1
	local plain = {}
	local function Flush()
		local joined = table.concat(run)
		if joined ~= "" then segments[#segments + 1] = { joined, color } end
		run = {}
	end
	local function Add(value)
		run[#run + 1] = value
		plain[#plain + 1] = value
	end
	while position <= #text do
		local stop = text:find("|", position, true) or #text + 1
		Add(text:sub(position, stop - 1))
		if stop > #text then break end
		local escape = text:sub(stop + 1, stop + 1)
		local code = text:match("^|c(%x%x%x%x%x%x%x%x)", stop)
		local name = text:match("^|cn([%w_]+):", stop)
		local textureBody = text:match("^|T(.-)|t", stop)
		local atlasBody = text:match("^|A(.-)|a", stop)
		local pluralBody = text:match("^|4([^;]*);", stop)
		local link = text:match("^|H.-|h", stop)
		local kstring = text:match("^|K(.-)|k", stop)
		if escape == "|" then
			Add("|")
			position = stop + 2
		elseif escape == "n" then
			Add("\n")
			position = stop + 2
		elseif code then
			Flush()
			color = HexColor(code)
			position = stop + 10
		elseif name then
			Flush()
			color = namedColor and namedColor(name) or color
			position = stop + #name + 4
		elseif escape == "r" then
			Flush()
			color = baseColor
			position = stop + 2
		elseif textureBody or atlasBody then
			Flush()
			local icon = textureBody and Markup.InlineTexture(textureBody) or atlasBody and Markup.InlineAtlas(atlasBody)
			if icon then segments[#segments + 1] = { icon = icon } end
			position = stop + (textureBody or atlasBody):len() + 4
		elseif pluralBody then
			Add(Plural(pluralBody, table.concat(plain)))
			position = stop + #pluralBody + 3
		elseif link then
			position = stop + #link
		elseif escape == "h" then
			position = stop + 2
		elseif kstring then
			Add(kstring)
			position = stop + #kstring + 4
		else
			Add("|")
			position = stop + 1
		end
	end
	Flush()
	return segments
end

return Markup
