--[[
GameTooltip's engine methods. The client's API documentation leaves most of
them out, so wowmock/api.lua lists them (API.UNDOCUMENTED).

SetOwner places the tooltip by its anchor type and clears its lines; Hide
clears the owner. Each line shows on the template's TextLeftN and TextRightN
font strings (SharedTooltipArtTemplate has the first two; the mock makes the
others from TooltipTextLeftTemplate and TooltipTextRightTemplate), the right
text in line with the left one. The tooltip sizes itself to its lines with
10 units of padding and 2 between lines. Stand-ins: lines never wrap, and
the client's minimum width, padding and embedded frames are not modelled.
]]
return function(Mock)
	local Methods = Mock.Methods

	local PAD, GAP = 10, 2

	-- Where the tooltip goes for an anchor type: its point at the owner's point.
	local ANCHORS = {
		ANCHOR_TOP = { "BOTTOM", "TOP" },
		ANCHOR_BOTTOM = { "TOP", "BOTTOM" },
		ANCHOR_LEFT = { "BOTTOMRIGHT", "TOPLEFT" },
		ANCHOR_RIGHT = { "BOTTOMLEFT", "TOPRIGHT" },
		ANCHOR_TOPLEFT = { "BOTTOMLEFT", "TOPLEFT" },
		ANCHOR_TOPRIGHT = { "BOTTOMRIGHT", "TOPRIGHT" },
		ANCHOR_BOTTOMLEFT = { "TOPRIGHT", "BOTTOMLEFT" },
		ANCHOR_BOTTOMRIGHT = { "TOPLEFT", "BOTTOMRIGHT" },
	}

	local function IsTooltip(self) return self.__type == "GameTooltip" end

	-- The font string for line `index` on `side` ("Left" or "Right").
	local function LineText(self, side, index)
		local texts = self.__state.lineTexts
		if not texts then
			texts = { Left = { self.TextLeft1, self.TextLeft2 }, Right = { self.TextRight1, self.TextRight2 } }
			self.__state.lineTexts = texts
		end
		local text = texts[side][index]
		if not text then
			local name = self:GetName()
			local template = "TooltipText" .. side .. "Template"
			text = self:CreateFontString(name and name .. "Text" .. side .. index, "ARTWORK",
				Mock.regionTemplates[template] and template or "GameTooltipText")
			texts[side][index] = text
		end
		return text
	end

	-- Places the lines top to bottom and sizes the tooltip around them.
	local function Layout(self)
		local width, y = 0, PAD
		for index = 1, self.__state.numLines or 0 do
			local left, right = LineText(self, "Left", index), LineText(self, "Right", index)
			left:ClearAllPoints()
			left:SetPoint("TOPLEFT", self, "TOPLEFT", PAD, -y)
			local lineWidth, height = left:GetStringWidth(), left:GetStringHeight()
			if right:IsShown() then
				right:ClearAllPoints()
				right:SetPoint("TOPRIGHT", self, "TOPRIGHT", -PAD, -y)
				lineWidth = lineWidth + 2 * PAD + right:GetStringWidth()
				height = math.max(height, right:GetStringHeight())
			end
			width = math.max(width, lineWidth)
			y = y + height + GAP
		end
		self:SetSize(width + 2 * PAD, y - GAP + PAD)
	end

	local function SetLineText(text, value, r, g, b)
		if value == nil then return text:Hide() end
		text:SetText(value)
		text:SetTextColor(r or NORMAL_FONT_COLOR.r, g or NORMAL_FONT_COLOR.g, b or NORMAL_FONT_COLOR.b)
		text:Show()
	end

	local function AddLine(self, leftText, rightText, lr, lg, lb, rr, rg, rb)
		local index = (self.__state.numLines or 0) + 1
		self.__state.numLines = index
		SetLineText(LineText(self, "Left", index), leftText, lr, lg, lb)
		SetLineText(LineText(self, "Right", index), rightText, rr, rg, rb)
		Layout(self)
	end

	function Methods:ClearLines()
		for index = 1, self.__state.numLines or 0 do
			LineText(self, "Left", index):Hide()
			LineText(self, "Right", index):Hide()
		end
		self.__state.numLines = 0
	end
	function Methods:NumLines() return self.__state.numLines or 0 end
	function Methods:AddLine(text, r, g, b) AddLine(self, text, nil, r, g, b) end
	function Methods:AddDoubleLine(leftText, rightText, lr, lg, lb, rr, rg, rb)
		AddLine(self, leftText, rightText, lr, lg, lb, rr, rg, rb)
	end

	function Methods:SetOwner(owner, anchorType, offsetX, offsetY)
		anchorType = anchorType or "ANCHOR_LEFT"
		self.__state.owner, self.__state.anchorType = owner, anchorType
		self:ClearLines()
		local anchor = ANCHORS[anchorType]
		if anchor then
			self:ClearAllPoints()
			self:SetPoint(anchor[1], owner, anchor[2], offsetX or 0, offsetY or 0)
		end
	end
	function Methods:GetOwner() return self.__state.owner end
	function Methods:IsOwned(frame) return frame ~= nil and self.__state.owner == frame end
	function Methods:GetAnchorType() return self.__state.anchorType end

	-- A tooltip's SetText is ClearLines and AddLine.
	local SetText = Methods.SetText
	function Methods:SetText(text, r, g, b)
		if not IsTooltip(self) then return SetText(self, text) end
		self:ClearLines()
		AddLine(self, text, nil, r, g, b)
	end

	-- A hidden tooltip has no owner.
	local Hide = Methods.Hide
	function Methods:Hide()
		Hide(self)
		if IsTooltip(self) then self.__state.owner = nil end
	end
end
