--[[
A text dump of a region's frame tree, one line per region with its resolved
rect, strata or draw layer, level and shown state, then its anchors, a stored
size the anchors override, and the calls the host did not implement.
]]
local Scene = require("wowproof.scene")

local Tree = {}

-- Two decimals at most, without trailing zeros.
local function Number(value)
	local text = string.format("%.2f", value):gsub("%.?0+$", "")
	if text == "-0" or text == "" then return "0" end
	return text
end

local function Ref(adapter, region)
	local name = adapter.Name(region)
	if name then return name end
	local key = adapter.Key and adapter.Key(region)
	if key then return "." .. key end
	return "#" .. tostring(adapter.Order(region))
end

-- `Frame PlayerFrame`, `Texture .Background` (its key on the parent) or
-- `Texture #812` (its creation index).
function Tree.Label(adapter, region)
	return (adapter.Type(region) or "?") .. " " .. Ref(adapter, region)
end

-- The region and its descendants; `skip(region)` (optional) leaves a
-- descendant's subtree out.
function Tree.Collect(adapter, region, out, skip)
	out = out or {}
	out[#out + 1] = region
	for _, child in ipairs(adapter.Children(region)) do
		if not (skip and skip(child)) then Tree.Collect(adapter, child, out, skip) end
	end
	return out
end

local function Strata(adapter, region)
	local node = region
	while node do
		local strata = adapter.Strata(node)
		if strata then return strata end
		node = adapter.Parent(node)
	end
	return "MEDIUM"
end

local function ShownState(adapter, region)
	if not adapter.Shown(region) then return "hidden" end
	local node = adapter.Parent(region)
	while node do
		if not adapter.Shown(node) then return "shown, parent hidden" end
		node = adapter.Parent(node)
	end
	return "shown"
end

local function RectText(rect)
	if not rect then return "unresolved" end
	return string.format("x=%s y=%s w=%s h=%s", Number(rect.left), Number(rect.top), Number(rect.width), Number(rect.height))
end

local function AnchorLines(adapter, region)
	local lines = {}
	for _, point in ipairs(adapter.Points(region)) do
		local target = point.relativeTo and Ref(adapter, point.relativeTo) or "parent"
		if point.all then
			lines[#lines + 1] = "anchor all points to " .. target
		else
			lines[#lines + 1] = string.format("anchor %s to %s %s %s,%s", point.point, target,
				point.relativePoint or point.point, Number(point.x or 0), Number(point.y or 0))
		end
	end
	return lines
end

-- A stored width or height (in the region's own units) that differs from the
-- one its anchors resolve to. A stored 0 means "from the anchors" and is fine.
local function SizeLine(adapter, layout, region, rect)
	if not rect or (adapter.FillOf and adapter.FillOf(region)) then return nil end
	local width, height = adapter.Size(region)
	local scale = layout:Scale(region)
	local resolvedWidth, resolvedHeight = rect.width / scale, rect.height / scale
	local wide = (width or 0) ~= 0 and math.abs(width - resolvedWidth) > 0.01
	local high = (height or 0) ~= 0 and math.abs(height - resolvedHeight) > 0.01
	if not wide and not high then return nil end
	return string.format("! size %sx%s stored, %sx%s from the anchors", Number(width), Number(height),
		Number(resolvedWidth), Number(resolvedHeight))
end

-- Names with their counts, most frequent first: { { name, count } }.
function Tree.Count(names)
	local counts, list = {}, {}
	for _, name in ipairs(names) do
		if not counts[name] then list[#list + 1] = name end
		counts[name] = (counts[name] or 0) + 1
	end
	table.sort(list, function(a, b)
		if counts[a] ~= counts[b] then return counts[a] > counts[b] end
		return a < b
	end)
	local out = {}
	for index, name in ipairs(list) do out[index] = { name = name, count = counts[name] } end
	return out
end

function Tree.FormatCounts(counts)
	local parts = {}
	for index, entry in ipairs(counts) do
		parts[index] = entry.count > 1 and string.format("%s x%d", entry.name, entry.count) or entry.name
	end
	return table.concat(parts, ", ")
end

-- Every call in the tree under `root` the host did not implement, counted by
-- method name; nil when the adapter can't tell.
function Tree.Gaps(adapter, root, skip)
	if not adapter.Gaps then return nil end
	local names = {}
	for _, region in ipairs(Tree.Collect(adapter, root, nil, skip)) do
		for _, name in ipairs(adapter.Gaps(region)) do names[#names + 1] = name end
	end
	return Tree.Count(names)
end

-- `view` (optional) is the rendered picture: { left, top, scale }; `skip`
-- (optional) leaves the subtrees it returns true for out.
function Tree.Render(adapter, layout, root, view, skip)
	local lines = { "# Frame tree. Rects are screen pixels from the top left of the screen." }
	if view then
		lines[#lines + 1] = string.format("# PNG pixel = (screen - (%s, %s)) * %s", Number(view.left), Number(view.top),
			Number(view.scale or 1))
	end
	local function Walk(region, depth)
		local indent = string.rep("  ", depth)
		local rect = layout:Rect(region)
		local order
		if Scene.IsRegion(adapter, region) then
			local layer, sublevel = adapter.Layer(region)
			order = string.format("%s:%s", layer or "ARTWORK", Number(sublevel or 0))
		else
			order = string.format("%s level=%s", Strata(adapter, region), Number(adapter.Level(region) or 0))
		end
		local alpha = adapter.Alpha(region)
		lines[#lines + 1] = string.format("%s%s  %s  %s  %s%s", indent, Tree.Label(adapter, region), RectText(rect),
			order, ShownState(adapter, region), alpha < 1 and "  alpha=" .. Number(alpha) or "")
		local details = AnchorLines(adapter, region)
		details[#details + 1] = SizeLine(adapter, layout, region, rect)
		local gaps = adapter.Gaps and adapter.Gaps(region)
		if gaps and #gaps > 0 then details[#details + 1] = "! not implemented: " .. Tree.FormatCounts(Tree.Count(gaps)) end
		for _, detail in ipairs(details) do lines[#lines + 1] = indent .. "    " .. detail end
		for _, child in ipairs(adapter.Children(region)) do
			if not (skip and skip(child)) then Walk(child, depth + 1) end
		end
	end
	Walk(root, 0)
	return table.concat(lines, "\n") .. "\n"
end

return Tree
