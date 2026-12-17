local Scene = require("wowproof.scene")

return function(options)
	options = options or {}
	local isSecret = options.isSecret or function() return false end
	local reveal = options.reveal or function(value) return value end
	local objects = options.objects or function() return {} end
	local globals = options.globals or {}
	-- The methods the mock implements; a recorded call to any other is a gap.
	local loadedMock = package.loaded["wowmock"]
	local methods = options.methods or (type(loadedMock) == "table" and loadedMock.Methods) or nil
	-- min, max and value of a bar a timer drives (SetTimerDuration), or nil.
	local timerValues = options.timerValues or (type(loadedMock) == "table" and loadedMock.TimerValues)
		or function() return nil end
	-- What playing animations change in a region's drawing (Mock.AnimationState), or nil.
	local animationState = options.animationState or (type(loadedMock) == "table" and loadedMock.AnimationState)
		or function() return nil end

	-- The host clock's time in seconds, for cooldowns.
	local now = options.now or function() return type(loadedMock) == "table" and loadedMock.time or 0 end

	local function Plain(value)
		if isSecret(value) then return reveal(value) end
		return value
	end

	local function State(region)
		return rawget(region, "__state")
	end

	local function LastCall(region, name)
		local calls = rawget(region, "__calls") or {}
		for index = #calls, 1, -1 do
			if calls[index][1] == name then return calls[index] end
		end
	end

	local function Color(color)
		if not color then return nil end
		return { Plain(color[1]), Plain(color[2]), Plain(color[3]), Plain(color[4]) }
	end

	local function TexCoords(coords)
		if type(coords) ~= "table" or #coords < 4 then return nil end
		local plain = {}
		for index, value in ipairs(coords) do plain[index] = Plain(value) end
		return plain
	end

	-- A vector table ({ x, y } or CreateVector2D's) as { x, y }, or nil.
	local function Point(vector)
		if type(vector) ~= "table" then return nil end
		local x, y = Plain(vector.x or vector[1]), Plain(vector.y or vector[2])
		if type(x) ~= "number" or type(y) ~= "number" then return nil end
		return { x = x, y = y }
	end

	local order = setmetatable({}, { __mode = "k" })
	local function Order(region)
		if not order[region] then
			for index, object in ipairs(objects()) do order[object] = index end
		end
		return order[region] or 0
	end

	local adapter = {}

	function adapter.Parent(region)
		local parent = State(region).parent
		if type(parent) == "table" and rawget(parent, "__state") then return parent end
		return nil
	end

	function adapter.Children(region)
		local state = State(region)
		local children = {}
		for child in pairs(state.kids or {}) do
			if State(child).parent == region then children[#children + 1] = child end
		end
		table.sort(children, function(a, b) return Order(a) < Order(b) end)
		return children
	end

	adapter.Order = Order

	-- Like the client, a scroll frame always clips its scroll child.
	function adapter.ClipsChildren(region)
		if adapter.Type(region) == "ScrollFrame" then return true end
		local call = LastCall(region, "SetClipsChildren")
		return State(region).clipsChildren == true or (call ~= nil and call[2] == true)
	end

	-- The slider whose thumb texture `region` is, or nil.
	function adapter.ThumbOf(region)
		local parent = adapter.Parent(region)
		if parent and adapter.Type(parent) == "Slider" and State(parent).thumb == region then return parent end
		return nil
	end

	-- Like the client, a slider is vertical until SetOrientation.
	function adapter.Slider(region)
		if adapter.Type(region) ~= "Slider" then return nil end
		local state = State(region)
		return {
			min = Plain(state.min) or 0,
			max = Plain(state.max) or 0,
			value = Plain(state.value) or 0,
			orientation = state.orientation or "VERTICAL",
		}
	end

	-- The mouse is over the frame (Mock.SetHovered), or a button locked its highlight.
	function adapter.Hovered(region)
		local state = State(region)
		return state.hovered == true or state.highlightLocked == true
	end

	function adapter.SnapsToPixelGrid(region)
		return State(region).snapToPixelGrid ~= false
	end

	function adapter.IgnoresParentScale(region)
		return State(region).ignoreParentScale == true
	end

	function adapter.FillOf(region)
		local parent = adapter.Parent(region)
		if parent and State(parent).fill == region then return parent end
		return nil
	end

	function adapter.Type(region)
		return rawget(region, "__type")
	end

	function adapter.Name(region)
		return State(region).name
	end

	function adapter.Key(region)
		local parent = State(region).parent
		if type(parent) ~= "table" then return nil end
		local keys = {}
		for key, value in pairs(parent) do
			if value == region and type(key) == "string" and key:sub(1, 2) ~= "__" then keys[#keys + 1] = key end
		end
		table.sort(keys)
		return keys[1]
	end

	-- Recorded calls this adapter reads back, so the render honours them.
	local READ_FROM_CALLS = {
		SetDrawLayer = true, SetClipsChildren = true, SetJustifyH = true, SetJustifyV = true,
		SetUnit = true, SetModel = true, SetDisplayInfo = true, SetCreature = true, ClearModel = true,
		SetPortraitZoom = true, SetDesaturation = true,
	}

	if methods then
		function adapter.Gaps(region)
			local gaps = {}
			for _, call in ipairs(rawget(region, "__calls") or {}) do
				local name = call[1]
				if not methods[name] and not READ_FROM_CALLS[name] then gaps[#gaps + 1] = name end
			end
			return gaps
		end
	end

	function adapter.Points(region)
		local points = {}
		for _, point in ipairs(State(region).points or {}) do
			if point[1] == "ALL" then
				points[#points + 1] = { all = true, relativeTo = point[2] }
			else
				points[#points + 1] = {
					point = point[1],
					relativeTo = point[2],
					relativePoint = point[3],
					x = Plain(point[4]),
					y = Plain(point[5]),
				}
			end
		end
		return points
	end

	function adapter.Size(region)
		local state = State(region)
		return Plain(state.width) or 0, Plain(state.height) or 0
	end

	function adapter.Scale(region)
		return Plain(State(region).scale) or 1
	end

	function adapter.Shown(region)
		return Plain(State(region).shown) ~= false
	end

	-- An Alpha animation sets the alpha it draws at, whatever the region's own.
	function adapter.Alpha(region)
		local animation = animationState(region)
		if animation and animation.alpha then return animation.alpha end
		local alpha = Plain(State(region).alpha)
		if alpha == nil then return 1 end
		return alpha
	end

	-- Translation and scale animations as a draw transform for the layout
	-- (Layout:Rect), or nil. Rotation turns the region's own quad when it draws
	-- (Layout:Rotation); its rect stays unturned.
	function adapter.Transform(region)
		local animation = animationState(region)
		if not animation then return nil end
		return {
			x = animation.x, y = animation.y,
			scaleX = animation.scaleX, scaleY = animation.scaleY, origin = animation.origin,
			rotation = animation.rotation, rotationOrigin = animation.rotationOrigin,
		}
	end

	function adapter.IgnoresParentAlpha(region)
		return State(region).ignoreParentAlpha == true
	end

	function adapter.Strata(region)
		return State(region).strata
	end

	function adapter.Level(region)
		return Plain(State(region).level) or 0
	end

	function adapter.Layer(region)
		local call = LastCall(region, "SetDrawLayer")
		if call then return call[2], call[3] end
		return State(region).layer, State(region).sublevel
	end

	-- The flipbook cell inside the region's own texture coordinates (left,
	-- right, top, bottom, or the 8 corner values of an unrotated rectangle):
	-- cells run left to right, then top to bottom.
	local function FlipBookCoords(coords, flipbook)
		local left, right, top, bottom = 0, 1, 0, 1
		if coords and #coords >= 8 then
			left, top, right, bottom = coords[1], coords[2], coords[5], coords[4]
		elseif coords then
			left, right, top, bottom = coords[1], coords[2], coords[3], coords[4]
		end
		local column = flipbook.index % flipbook.columns
		local row = math.floor(flipbook.index / flipbook.columns)
		local width, height = (right - left) / flipbook.columns, (bottom - top) / flipbook.rows
		return { left + column * width, left + (column + 1) * width, top + row * height, top + (row + 1) * height }
	end

	-- SetDesaturated and SetDesaturation set the same strength: the last call wins.
	local function Desaturation(region)
		local calls = rawget(region, "__calls") or {}
		for index = #calls, 1, -1 do
			local name, value = calls[index][1], Plain(calls[index][2])
			if name == "SetDesaturated" then return value and 1 or 0 end
			if name == "SetDesaturation" then return value end
		end
		return 0
	end

	-- Enum.UITextureSliceMode values, by the names Texture(r) gives.
	local SLICE_MODES = { [0] = "STRETCHED", [1] = "TILED" }

	function adapter.Texture(region)
		local state = State(region)
		local desaturation = Desaturation(region)
		local gradient
		if state.gradient then
			gradient = { orientation = state.gradient[1], from = Color(state.gradient[2]), to = Color(state.gradient[3]) }
		end
		local bar = adapter.FillOf(region)
		local barState = bar and State(bar) or {}
		local file = state.texture or barState.texture
		if file ~= nil and type(file) ~= "string" then file = tostring(file) end
		local atlas
		if file and file:sub(1, 6) == "atlas:" then atlas, file = state.atlas or file:sub(7), nil end
		local texCoords = TexCoords(state.texCoords)
		local animation = animationState(region)
		if animation and animation.flipbook then texCoords = FlipBookCoords(texCoords, animation.flipbook) end
		return {
			color = Color(state.colorTexture),
			vertexColor = Color(barState.color) or Color(state.vertexColor),
			file = file,
			atlas = atlas,
			gradient = gradient,
			blend = state.blendMode,
			desaturated = desaturation > 0,
			desaturation = desaturation,
			slice = state.sliceMargins,
			sliceMode = SLICE_MODES[Plain(state.sliceMode)] or Plain(state.sliceMode),
			tileH = state.horizTile,
			tileV = state.vertTile,
			texCoords = texCoords,
			rotation = Plain(state.rotation),
			rotationPoint = Point(state.rotationPoint),
			wrapH = state.wrapH,
			wrapV = state.wrapV,
		}
	end

	local function LineEnd(anchor)
		if not anchor then return nil end
		return { point = anchor[1], relativeTo = anchor[2], x = Plain(anchor[3]) or 0, y = Plain(anchor[4]) or 0 }
	end

	function adapter.Line(region)
		if adapter.Type(region) ~= "Line" then return nil end
		local state = State(region)
		local thickness = Plain(state.thickness)
		return {
			startPoint = LineEnd(state.startPoint),
			endPoint = LineEnd(state.endPoint),
			thickness = thickness == nil and 1 or thickness,
		}
	end

	function adapter.Masks(region)
		local masks = {}
		for _, mask in ipairs(State(region).masks or {}) do
			if type(mask) == "table" and rawget(mask, "__state") then masks[#masks + 1] = mask end
		end
		return masks
	end

	-- Enum.StatusBarFillStyle values, by the names Bar(r) gives.
	local FILL_STYLES = { [0] = "STANDARD", [1] = "STANDARD_NO_RANGE_FILL", [2] = "CENTER", [3] = "REVERSE" }

	function adapter.Bar(region)
		if adapter.Type(region) ~= "StatusBar" then return nil end
		local state = State(region)
		local fill = state.fill and State(state.fill) or {}
		local min, max, value = timerValues(region)
		if not min then min, max, value = state.min, state.max, state.value end
		return {
			min = Plain(min),
			max = Plain(max),
			value = Plain(value),
			orientation = state.orientation,
			reverse = state.reverseFill == true,
			fillStyle = FILL_STYLES[Plain(state.fillStyle)] or Plain(state.fillStyle),
			rotatesTexture = state.rotatesTexture == true,
			color = Color(state.color) or Color(fill.vertexColor) or Color(fill.colorTexture),
			file = state.texture,
		}
	end

	local MODEL_SOURCES = { SetUnit = "unit", SetModel = "file", SetDisplayInfo = "displayId", SetCreature = "creatureId" }

	function adapter.Model(region)
		if not Scene.IsModel(adapter, region) then return nil end
		local state = State(region)
		local info = { zoom = 0, desaturation = 0 }
		for _, call in ipairs(rawget(region, "__calls") or {}) do
			local name = call[1]
			if name == "ClearModel" or MODEL_SOURCES[name] then
				info.unit, info.file, info.displayId, info.creatureId = nil, nil, nil, nil
				if MODEL_SOURCES[name] then info[MODEL_SOURCES[name]] = Plain(call[2]) end
			elseif name == "SetPortraitZoom" then
				info.zoom = Plain(call[2])
			elseif name == "SetDesaturation" then
				info.desaturation = Plain(call[2])
			end
		end
		local modelAlpha = Plain(state.modelAlpha)
		info.modelAlpha = modelAlpha == nil and 1 or modelAlpha
		return info
	end

	local function FontObject(value)
		if type(value) == "string" then value = globals[value] end
		if type(value) == "table" and rawget(value, "__state") then return value end
		return nil
	end

	-- An edit box's text, like a font string's: left-justified, one line
	-- centred or several from the top, inside its text insets.
	local function EditBoxText(region, text)
		local state = State(region)
		local insets = state.textInsets or {}
		local multiLine = state.multiLine == true
		text.justifyH = text.justifyH or "LEFT"
		text.justifyV = text.justifyV or (multiLine and "TOP" or "MIDDLE")
		text.wordWrap = multiLine
		text.insets = { left = Plain(insets[1]) or 0, right = Plain(insets[2]) or 0,
			top = Plain(insets[3]) or 0, bottom = Plain(insets[4]) or 0 }
		return text
	end

	function adapter.Text(region)
		local kind = adapter.Type(region)
		if kind ~= "FontString" and kind ~= "EditBox" then return nil end
		local state = State(region)
		local font = state.font
		local fontObject = FontObject(state.fontObject)
		local inherited = fontObject and State(fontObject)
		font = font or (inherited and inherited.font) or {}
		local shadowOffset = state.shadowOffset or (inherited and inherited.shadowOffset)
		local shadowColor = state.shadowColor or (inherited and inherited.shadowColor)
		local justifyH = state.justifyH or (LastCall(region, "SetJustifyH") or {})[2]
		local justifyV = state.justifyV or (LastCall(region, "SetJustifyV") or {})[2]
		local text = {
			text = Plain(state.text),
			font = font[1],
			size = Plain(font[2]) or 12,
			flags = font[3],
			color = Color(state.textColor) or (inherited and Color(inherited.textColor)),
			justifyH = justifyH,
			justifyV = justifyV,
			wordWrap = state.wordWrap,
			nonSpaceWrap = state.nonSpaceWrap,
			maxLines = Plain(state.maxLines),
			spacing = Plain(state.spacing),
			shadow = shadowOffset and {
				x = Plain(shadowOffset[1]) or 0, y = Plain(shadowOffset[2]) or 0,
				color = Color(shadowColor) or { 0, 0, 0, 1 },
			} or nil,
		}
		if kind == "EditBox" then return EditBoxText(region, text) end
		return text
	end

	-- A cooldown at the clock's time, or the time it paused at. The swipe draws
	-- unless SetDrawSwipe(false), the edge only after SetDrawEdge(true).
	function adapter.Cooldown(region)
		if adapter.Type(region) ~= "Cooldown" then return nil end
		local state = State(region)
		local cooldown = state.cooldown or {}
		local fontObject = FontObject(state.countdownFont)
		local font = fontObject and State(fontObject).font
		return {
			start = Plain(cooldown.start),
			duration = Plain(cooldown.duration),
			modRate = Plain(cooldown.modRate) or 1,
			now = state.paused and state.pausedAt or now(),
			reverse = Plain(state.reverse) == true,
			drawSwipe = Plain(state.drawSwipe) ~= false,
			drawEdge = Plain(state.drawEdge) == true,
			swipeColor = Color(state.swipeColor),
			swipeTexture = state.swipeTexture,
			edgeTexture = state.edgeTexture,
			edgeColor = Color(state.edgeColor),
			edgeScale = Plain(state.edgeScale),
			hideCountdownNumbers = Plain(state.hideCountdownNumbers) == true,
			countdownFont = font and font[1] and { font[1], Plain(font[2]) or 12, font[3] } or nil,
		}
	end

	-- Like the client's OnSizeChanged: every backdrop sets its texture
	-- coordinates again for the size the layout gives its frame, so the edges
	-- repeat as they do in game. The frame's own backdropRepeat stays.
	function adapter.Settle(layout)
		local mixin = globals.BackdropTemplateMixin
		for _, frame in ipairs(objects()) do
			local state = State(frame)
			local rect = state and state.backdrop and state.backdropSizeScript and layout:StaticRect(frame)
			local setup = rect and (rawget(frame, "SetupTextureCoordinates") or (mixin and mixin.SetupTextureCoordinates))
			if setup then
				local scale = layout:Scale(frame)
				local width, height = rect.width / scale, rect.height / scale
				local repeats = state.backdropRepeat
				setup(setmetatable({
					GetWidth = function() return width end,
					GetHeight = function() return height end,
					GetEffectiveScale = function() return frame:GetEffectiveScale() end,
					GetEdgeSize = function() return frame:GetEdgeSize() end,
				}, { __index = frame }))
				state.backdropRepeat = repeats
			end
		end
	end

	-- A |cnNAME: colour code's colour: the global colour object NAME.
	function adapter.NamedColor(name)
		local color = globals[name]
		if type(color) ~= "table" or type(color.r) ~= "number" then return nil end
		return { color.r, color.g, color.b, color.a or 1 }
	end

	return adapter
end
