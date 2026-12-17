--[[
Animation groups on the mock clock (Mock.time). Mock.Advance steps every
playing group whose owner is visible: Mock.StepAnimations(elapsed).

A group plays its animations in passes. Each order is a block as long as its
longest animation (start delay + duration + end delay), and the blocks run one
after another. An animation counts from the start of its block plus its start
delay; before that it has no effect, and once done it holds its end value
until the group stops. The state is a function of the pass time, so reverse
play (Play(true)) and BOUNCE run the same pass backwards. REPEAT and BOUNCE
fire OnLoop(loopState) between passes; Finish() ends a loop after its pass.

What a region draws comes from Mock.AnimationState(region), computed on demand
from the playing (or paused) groups: alpha (absolute, like FromAlpha/ToAlpha),
translation, scale with its origin, rotation (state only) and the flipbook
cell. Only SetToFinalAlpha leaves a mark when the group ends: the region keeps
the final alpha. Smoothing curves (IN, OUT, IN_OUT) are quadratic, a guess at
the client's curve.

Specs may still pin an animation's eased progress with __state.progress (or
SetSmoothProgress); a pinned animation draws at that progress while its group
plays or is paused.
]]
return function(Mock)
	local Methods = Mock.Methods
	local NewObject = Mock.NewObject

	local function Record(self, name, ...)
		self.__calls[#self.__calls + 1] = { name, ... }
	end

	local function IsGroup(obj)
		return rawget(obj, "__type") == "AnimationGroup"
	end

	local function IsAnimation(obj)
		local s = rawget(obj, "__state")
		return s ~= nil and s.isAnimation == true
	end

	function Mock.IsAnimationObject(obj)
		return IsGroup(obj) or IsAnimation(obj)
	end

	-- Groups that play or are paused, in the order they started.
	Mock.animating = Mock.animating or {}

	-- Calls on groups and animations stay recorded in __calls, as before the
	-- mock implemented them, so specs that read them keep working. These were
	-- implemented (or record themselves) and never were.
	local UNRECORDED = { Play = true, Stop = true, Pause = true, IsPlaying = true, GetSmoothProgress = true,
		CreateAnimation = true, SetScale = true, GetScale = true }

	-- Methods the mock shares between regions and animations by name: groups
	-- and animations take `forGroup` / `forAnimation`, the rest the old one.
	local function Override(name, forGroup, forAnimation)
		local base = Methods[name]
		Methods[name] = function(self, ...)
			local own = (forGroup and IsGroup(self) and forGroup) or (forAnimation and IsAnimation(self) and forAnimation)
			if own then
				if not UNRECORDED[name] then Record(self, name, ...) end
				return own(self, ...)
			end
			if base then return base(self, ...) end
			Record(self, name, ...)
		end
	end

	local function Clamp(value)
		if value < 0 then return 0 end
		if value > 1 then return 1 end
		return value
	end

	local EASE = {
		NONE = function(p) return p end,
		IN = function(p) return p * p end,
		OUT = function(p) return 1 - (1 - p) * (1 - p) end,
		IN_OUT = function(p)
			if p < 0.5 then return 2 * p * p end
			return 1 - 2 * (1 - p) * (1 - p)
		end,
	}

	local function Shown(obj)
		while type(obj) == "table" and rawget(obj, "__state") do
			local shown = obj.__state.shown
			if Mock.IsSecret(shown) then shown = shown.secretValue end
			if not shown then return false end
			obj = obj.__state.parent
		end
		return true
	end

	-- Groups and their animations --------------------------------------------

	local function Animations(group)
		return group.__state.animations
	end

	local function Owner(group)
		return group.__state.parent
	end

	-- The region an animation moves: SetTarget, a child key of the group's
	-- owner, or the owner itself.
	local function Target(anim)
		local s = anim.__state
		if s.target then return s.target end
		local owner = Owner(s.parent)
		if s.childKey and type(owner) == "table" then return owner[s.childKey] end
		return owner
	end

	local function Span(anim)
		local s = anim.__state
		return s.startDelay + s.duration + s.endDelay
	end

	-- Length of one pass, and where each order's block starts in it.
	local function Blocks(group)
		local lengths = {}
		for _, anim in ipairs(Animations(group)) do
			local order = anim.__state.order
			lengths[order] = math.max(lengths[order] or 0, Span(anim))
		end
		local orders = {}
		for order in pairs(lengths) do orders[#orders + 1] = order end
		table.sort(orders)
		local starts, total = {}, 0
		for _, order in ipairs(orders) do
			starts[order] = total
			total = total + lengths[order]
		end
		return total, starts
	end

	local function PassLength(group)
		return (Blocks(group))
	end

	-- When the animation starts and ends in the pass.
	local function Window(anim)
		local _, starts = Blocks(anim.__state.parent)
		local s = anim.__state
		local begin = (starts[s.order] or 0) + s.startDelay
		return begin, begin + s.duration
	end

	-- The pass time the group shows: elapsed, or counted back in reverse.
	local function PassTime(group)
		local s = group.__state
		local length = PassLength(group)
		local elapsed = math.min(s.elapsed, length)
		if s.reverse then return length - elapsed end
		return elapsed
	end

	-- Raw progress of an animation at pass time t; nil before it starts.
	local function ProgressAt(anim, t)
		local begin, finish = Window(anim)
		if t < begin then return nil end
		if finish <= begin then return 1 end
		return Clamp((t - begin) / (finish - begin))
	end

	local function Playing(group)
		return group.__state.playing == true
	end

	local function Smooth(anim, progress)
		local ease = EASE[anim.__state.smoothing] or EASE.NONE
		return ease(progress)
	end

	-- Eased progress the animation draws at, or nil when it has no effect.
	local function DrawProgress(anim)
		local s = anim.__state
		local group = s.parent
		if not Playing(group) then return nil end
		if s.progress ~= nil then return s.progress end
		local raw = ProgressAt(anim, PassTime(group))
		return raw and Smooth(anim, raw)
	end

	local function Run(obj, script, ...)
		Methods.RunScript(obj, script, ...)
	end

	-- Fires OnPlay and OnFinished of the animations the pass time reached.
	local function FireAnimationEvents(group)
		local s = group.__state
		local t = PassTime(group)
		for _, anim in ipairs(Animations(group)) do
			local a = anim.__state
			local begin, finish = Window(anim)
			local started, done
			if s.reverse then started, done = t <= finish, t <= begin
			else started, done = t >= begin, t >= finish end
			if started and not a.phase then
				a.phase = "playing"
				Run(anim, "OnPlay")
			end
			if done and a.phase == "playing" then
				a.phase = "done"
				Run(anim, "OnFinished", false)
			end
		end
	end

	local function ResetAnimations(group)
		for _, anim in ipairs(Animations(group)) do
			anim.__state.phase = nil
			anim.__state.progress = nil
		end
	end

	local function Untrack(group)
		for index, other in ipairs(Mock.animating) do
			if other == group then
				table.remove(Mock.animating, index)
				return
			end
		end
	end

	local function KeepFinalAlpha(group)
		local s = group.__state
		if not s.toFinalAlpha then return end
		for _, anim in ipairs(Animations(group)) do
			local target = Target(anim)
			if anim.__type == "Alpha" and type(target) == "table" and rawget(target, "__state") then
				local a = anim.__state
				target.__state.alpha = s.reverse and a.fromAlpha or a.toAlpha
			end
		end
	end

	local function Complete(group, requested)
		local s = group.__state
		KeepFinalAlpha(group)
		s.playing, s.paused, s.pendingFinish, s.done = false, false, nil, true
		s.elapsed, s.loopState = 0, "NONE"
		Untrack(group)
		Run(group, "OnFinished", requested == true)
	end

	local function Halt(group)
		local s = group.__state
		local wasPlaying = s.playing
		s.playing, s.paused, s.pendingFinish = false, false, nil
		s.elapsed, s.loopState = 0, "NONE"
		Untrack(group)
		if not wasPlaying then return end
		for _, anim in ipairs(Animations(group)) do
			if anim.__state.phase == "playing" then Run(anim, "OnStop", true) end
		end
		ResetAnimations(group)
		Run(group, "OnStop", true)
	end

	local function Start(group, reverse, offset)
		local s = group.__state
		s.playing, s.paused, s.done, s.pendingFinish = true, false, false, nil
		s.reverse = reverse == true
		s.elapsed = offset or 0
		s.loopState = s.looping == "NONE" and "NONE" or (s.reverse and "REVERSE" or "FORWARD")
		ResetAnimations(group)
		Mock.animating[#Mock.animating + 1] = group
		Run(group, "OnPlay")
		FireAnimationEvents(group)
	end

	-- Moves a playing group `elapsed` seconds on.
	local function Tick(group, elapsed)
		local s = group.__state
		s.elapsed = s.elapsed + elapsed * s.speed
		while s.playing do
			local length = PassLength(group)
			-- Steps of 0.1 add up to a hair under whole seconds.
			if s.elapsed < length - 1e-6 then
				FireAnimationEvents(group)
				break
			end
			local over = math.max(0, s.elapsed - length)
			s.elapsed = length
			FireAnimationEvents(group)
			if s.looping == "NONE" or s.pendingFinish or length <= 0 then
				Complete(group, s.pendingFinish)
				return
			end
			s.elapsed = over
			if s.looping == "BOUNCE" then s.reverse = not s.reverse end
			s.loopState = s.reverse and "REVERSE" or "FORWARD"
			ResetAnimations(group)
			Run(group, "OnLoop", s.loopState)
		end
		if s.playing then Run(group, "OnUpdate", elapsed) end
	end

	function Mock.StepAnimations(elapsed)
		local groups = {}
		for index, group in ipairs(Mock.animating) do groups[index] = group end
		for _, group in ipairs(groups) do
			local s = group.__state
			if s.playing and not s.paused and Shown(Owner(group)) then Tick(group, elapsed) end
		end
	end

	--[[
	What the animations playing on `region` change in its drawing, or nil:
	{ alpha = number or nil, x, y (translation in the region's units),
	  scaleX, scaleY, origin = { point, x, y }, rotation (radians),
	  flipbook = { rows, columns, frames, index } }.
	]]
	function Mock.AnimationState(region)
		local state
		for _, group in ipairs(Mock.animating) do
			for _, anim in ipairs(Animations(group)) do
				local p = Target(anim) == region and DrawProgress(anim)
				if p then
					state = state or { x = 0, y = 0, scaleX = 1, scaleY = 1, rotation = 0 }
					local a, kind = anim.__state, anim.__type
					if kind == "Alpha" then
						state.alpha = a.fromAlpha + (a.toAlpha - a.fromAlpha) * p
					elseif kind == "Translation" or kind == "LineTranslation" then
						state.x, state.y = state.x + a.offsetX * p, state.y + a.offsetY * p
					elseif kind == "Scale" or kind == "LineScale" then
						state.scaleX = state.scaleX * (a.scaleFrom[1] + (a.scaleTo[1] - a.scaleFrom[1]) * p)
						state.scaleY = state.scaleY * (a.scaleFrom[2] + (a.scaleTo[2] - a.scaleFrom[2]) * p)
						state.origin = a.origin
					elseif kind == "Rotation" then
						state.rotation = state.rotation + a.radians * p
						state.rotationOrigin = a.origin
					elseif kind == "FlipBook" then
						local rows, columns = math.max(1, a.rows), math.max(1, a.columns)
						local frames = a.frames > 0 and a.frames or rows * columns
						state.flipbook = { rows = rows, columns = columns, frames = frames,
							index = math.min(frames - 1, math.floor(p * frames)) }
					end
				end
			end
		end
		return state
	end

	-- Regions -----------------------------------------------------------------

	-- Virtual <AnimationGroup> templates XML defined: function(group) by name.
	Mock.animationTemplates = {}

	-- Builds the templates of a comma-separated `template` list into `group`.
	function Mock.ApplyAnimationTemplates(group, template)
		for part in (template or ""):gmatch("[^,%s]+") do
			local build = Mock.animationTemplates[part]
			if build then build(group) end
		end
	end

	function Methods:CreateAnimationGroup(name, template)
		local group = NewObject("AnimationGroup", self, name)
		local s = group.__state
		s.animations, s.looping, s.elapsed, s.speed, s.loopState = {}, "NONE", 0, 1, "NONE"
		Mock.ApplyAnimationTemplates(group, template)
		return group
	end

	function Methods:GetAnimationGroups()
		local groups = {}
		for _, obj in ipairs(Mock.objects) do
			if IsGroup(obj) and obj.__state.parent == self then groups[#groups + 1] = obj end
		end
		return unpack(groups)
	end

	function Methods:StopAnimating()
		for _, group in ipairs({ Methods.GetAnimationGroups(self) }) do Halt(group) end
	end

	-- Methods of groups (GROUP), animations (ANIM) or both (A). Other objects
	-- keep the mock's older behaviour for the same names.
	local A, GROUP, ANIM = {}, {}, {}

	-- Groups --------------------------------------------------------------------

	function GROUP:CreateAnimation(animationType, name)
		local anim = NewObject(animationType or "Animation", self, name)
		local s = anim.__state
		s.isAnimation = true
		s.duration, s.startDelay, s.endDelay, s.order, s.smoothing = 0, 0, 0, 1, "NONE"
		s.fromAlpha, s.toAlpha = 0, 0
		s.offsetX, s.offsetY = 0, 0
		s.scaleFrom, s.scaleTo = { 1, 1 }, { 1, 1 }
		s.origin = { "CENTER", 0, 0 }
		s.radians = 0
		s.rows, s.columns, s.frames, s.frameWidth, s.frameHeight = 1, 1, 0, 0, 0
		local animations = self.__state.animations
		if animations then animations[#animations + 1] = anim end
		return anim
	end

	function A:GetAnimations() return unpack(self.__state.animations or {}) end
	function A:RemoveAnimations()
		for _, anim in ipairs(self.__state.animations or {}) do anim.__state.parent = nil end
		self.__state.animations = {}
	end

	-- Play(reverse, offset): a paused group resumes; a playing one goes on.
	function GROUP:Play(reverse, offset)
		Record(self, "Play", reverse, offset)
		local s = self.__state
		if s.playing and s.paused then
			s.paused = false
		elseif not s.playing then
			Start(self, reverse, offset)
		end
	end
	function GROUP:Stop()
		Record(self, "Stop")
		Halt(self)
	end
	function GROUP:Pause()
		local s = self.__state
		if s.playing and not s.paused then
			s.paused = true
			Run(self, "OnPause")
		end
	end
	function GROUP:Restart(reverse, offset)
		Halt(self)
		GROUP.Play(self, reverse, offset)
	end
	function GROUP:Finish()
		local s = self.__state
		if s.playing then s.pendingFinish = true end
	end
	function GROUP:SetPlaying(playing)
		if playing then GROUP.Play(self) else GROUP.Stop(self) end
	end
	function GROUP:IsPlaying()
		return self.__state.playing == true and not self.__state.paused
	end
	function ANIM:IsPlaying()
		local group = self.__state.parent
		if self.__state.playing then return true end
		return group ~= nil and Playing(group) and self.__state.phase == "playing"
	end
	function A:IsPaused()
		if IsAnimation(self) then return A.IsPaused(self.__state.parent) end
		return self.__state.playing == true and self.__state.paused == true
	end
	function A:IsDone()
		if IsAnimation(self) then return self.__state.phase == "done" end
		return self.__state.done == true
	end
	function A:IsPendingFinish() return self.__state.pendingFinish == true end
	function A:IsReverse() return self.__state.reverse == true end
	function A:SetLooping(looping) self.__state.looping = looping or "NONE" end
	function A:GetLooping() return self.__state.looping end
	function A:GetLoopState() return self.__state.loopState or "NONE" end
	function A:SetToFinalAlpha(keep) self.__state.toFinalAlpha = keep == true end
	function A:IsSetToFinalAlpha() return self.__state.toFinalAlpha == true end
	function A:SetAnimationSpeedMultiplier(speed) self.__state.speed = speed end
	function A:GetAnimationSpeedMultiplier() return self.__state.speed end

	-- Animations ----------------------------------------------------------------

	function A:SetDuration(duration) self.__state.duration = duration end
	function A:GetDuration()
		if IsGroup(self) then return PassLength(self) end
		return self.__state.duration
	end
	function A:SetStartDelay(delay) self.__state.startDelay = delay end
	function A:GetStartDelay() return self.__state.startDelay end
	function A:SetEndDelay(delay) self.__state.endDelay = delay end
	function A:GetEndDelay() return self.__state.endDelay end
	function A:SetOrder(order) self.__state.order = order end
	function A:GetOrder() return self.__state.order end
	function A:SetSmoothing(smoothing) self.__state.smoothing = smoothing or "NONE" end
	function A:GetSmoothing() return self.__state.smoothing end

	function A:GetProgress()
		if IsGroup(self) then
			local length = PassLength(self)
			return length > 0 and Clamp(self.__state.elapsed / length) or 0
		end
		local group = self.__state.parent
		return Playing(group) and ProgressAt(self, PassTime(group)) or 0
	end
	function ANIM:GetSmoothProgress()
		if self.__state.progress ~= nil then return self.__state.progress end
		return Smooth(self, A.GetProgress(self))
	end
	function A:SetSmoothProgress(progress) self.__state.progress = progress end
	function A:GetElapsed()
		if IsGroup(self) then return self.__state.elapsed end
		local group = self.__state.parent
		if not Playing(group) then return 0 end
		local begin = Window(self)
		return math.max(0, math.min(self.__state.duration, PassTime(group) - begin))
	end
	function A:IsStopped() return not Methods.IsPlaying(self) end
	function A:IsDelaying()
		local group = self.__state.parent
		if not Playing(group) then return false end
		local begin, finish = Window(self)
		local t = PassTime(group)
		return t < begin or (t > finish and t <= finish + self.__state.endDelay)
	end

	function A:SetTarget(target)
		if type(target) == "string" then target = rawget(_G, target) end
		self.__state.target = target
	end
	function A:SetTargetName(name) self.__state.target = rawget(_G, name) end
	function A:SetTargetParent() self.__state.target, self.__state.childKey = nil, nil end
	function A:SetChildKey(key) self.__state.childKey = key end
	function A:SetTargetKey(key) self.__state.childKey = key end
	function A:GetTarget() return Target(self) end
	function A:GetRegionParent() return Owner(self.__state.parent) end

	function A:SetFromAlpha(alpha) self.__state.fromAlpha = alpha end
	function A:GetFromAlpha() return self.__state.fromAlpha end
	function A:SetToAlpha(alpha) self.__state.toAlpha = alpha end
	function A:GetToAlpha() return self.__state.toAlpha end

	function A:SetOffset(x, y) self.__state.offsetX, self.__state.offsetY = x or 0, y or 0 end
	function A:GetOffset() return self.__state.offsetX, self.__state.offsetY end

	-- Scale:SetScale(x, y) scales from 1 to x, y.
	function ANIM:SetScale(x, y)
		self.__state.scaleFrom, self.__state.scaleTo = { 1, 1 }, { x, y }
	end
	function ANIM:GetScale() return self.__state.scaleTo[1], self.__state.scaleTo[2] end
	function A:SetScaleFrom(x, y) self.__state.scaleFrom = { x, y } end
	function A:GetScaleFrom() return self.__state.scaleFrom[1], self.__state.scaleFrom[2] end
	function A:SetScaleTo(x, y) self.__state.scaleTo = { x, y } end
	function A:GetScaleTo() return self.__state.scaleTo[1], self.__state.scaleTo[2] end
	function A:SetOrigin(point, x, y) self.__state.origin = { point, x or 0, y or 0 } end
	function A:GetOrigin() return unpack(self.__state.origin) end

	function A:SetDegrees(degrees) self.__state.radians = math.rad(degrees) end
	function A:GetDegrees() return math.deg(self.__state.radians) end
	function A:SetRadians(radians) self.__state.radians = radians end
	function A:GetRadians() return self.__state.radians end

	for _, field in ipairs({ "Rows", "Columns", "Frames", "FrameWidth", "FrameHeight" }) do
		local key = field:sub(1, 1):lower() .. field:sub(2)
		A["SetFlipBook" .. field] = function(self, value) self.__state[key] = value end
		A["GetFlipBook" .. field] = function(self) return self.__state[key] end
	end

	for name, fn in pairs(A) do Override(name, fn, fn) end
	for name, fn in pairs(GROUP) do Override(name, fn, nil) end
	for name, fn in pairs(ANIM) do Override(name, nil, fn) end
end
