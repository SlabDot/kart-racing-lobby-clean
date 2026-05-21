--!nonstrict
-- UI/RangeSlider: two-handle slider for selecting a range [low, high].
--
-- local r = RangeSlider.new(parent, {
--   min = 0, max = 100, step = 1,
--   low = 20, high = 80,
--   size = UDim2.fromOffset(240, 30),
--   onChange = function(lo, hi) end,
-- })
-- r:setRange(10, 90); r:range() -> 10, 90
-- r.Changed:Connect(function(lo, hi) end)

local UserInputService = game:GetService("UserInputService")

local RS = game:GetService("ReplicatedStorage")
local Packages = RS:WaitForChild("Packages")
local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Signal = require(Packages.Signal)
local Maid   = require(Packages.Maid)

local RangeSlider = {}
local Class = {}
Class.__index = Class

local function snap(v, step) return step and math.floor(v / step + 0.5) * step or v end

function RangeSlider.new(parent, opts)
	opts = opts or {}
	local mn, mx = opts.min or 0, opts.max or 1
	local lo = math.clamp(opts.low or mn, mn, mx)
	local hi = math.clamp(opts.high or mx, lo, mx)

	local root = UI.Frame{
		Size = opts.size or UDim2.fromOffset(220, 30),
		Position = opts.position or UDim2.fromOffset(0, 0),
		BackgroundTransparency = 1,
	}
	local track = UI.Frame{
		Size = UDim2.new(1, -20, 0, 6),
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 10, 0.5, 0),
		BackgroundColor3 = Theme.color("stroke"),
		UI.Corner(3),
	}
	track.Parent = root
	local function pct(v) return (v - mn) / (mx - mn) end
	local fill = UI.Frame{
		Size = UDim2.fromScale(pct(hi) - pct(lo), 1),
		Position = UDim2.fromScale(pct(lo), 0),
		BackgroundColor3 = Theme.color("accent"),
		UI.Corner(3),
	}
	fill.Parent = track
	local function makeHandle(p)
		local h = UI.Frame{
			Size = UDim2.fromOffset(18, 18),
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(p, 0.5),
			BackgroundColor3 = Theme.color("text"),
			ZIndex = 2,
			UI.Corner(9),
			UI.Stroke(2, Theme.color("accent")),
		}
		h.Parent = track
		return h
	end
	local loH = makeHandle(pct(lo))
	local hiH = makeHandle(pct(hi))
	root.Parent = parent

	local self = setmetatable({
		_root = root, _track = track, _fill = fill,
		_lo = lo, _hi = hi, _min = mn, _max = mx, _step = opts.step,
		_loH = loH, _hiH = hiH,
		_dragging = nil,         -- "lo" | "hi" | nil
		_maid = Maid.new(),
		Changed = Signal.new(),
	}, Class)

	local function valueFrom(absX)
		local trackPos = track.AbsolutePosition.X
		local trackSize = track.AbsoluteSize.X
		if trackSize <= 0 then return self._lo end
		local p = math.clamp((absX - trackPos) / trackSize, 0, 1)
		return snap(mn + (mx - mn) * p, self._step)
	end

	self._maid:Give(loH.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			RangeSlider._active = self; self._dragging = "lo"
		end
	end))
	self._maid:Give(hiH.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			RangeSlider._active = self; self._dragging = "hi"
		end
	end))

	if opts.onChange then
		self._maid:Give(self.Changed:Connect(opts.onChange))
	end
	return self
end

-- Shared global handlers (once)
if not RangeSlider._bound then
	RangeSlider._bound = true
	UserInputService.InputEnded:Connect(function(input)
		if RangeSlider._active and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then
			RangeSlider._active._dragging = nil
			RangeSlider._active = nil
		end
	end)
	UserInputService.InputChanged:Connect(function(input)
		local s = RangeSlider._active
		if s == nil or s._dragging == nil then return end
		if input.UserInputType ~= Enum.UserInputType.MouseMovement and input.UserInputType ~= Enum.UserInputType.Touch then return end
		local trackPos = s._track.AbsolutePosition.X
		local trackSize = s._track.AbsoluteSize.X
		if trackSize <= 0 then return end
		local p = math.clamp((input.Position.X - trackPos) / trackSize, 0, 1)
		local v = s._min + (s._max - s._min) * p
		if s._step then v = math.floor(v / s._step + 0.5) * s._step end
		if s._dragging == "lo" then s:setRange(math.min(v, s._hi), s._hi)
		else s:setRange(s._lo, math.max(v, s._lo)) end
	end)
end

function Class:setRange(lo, hi)
	lo = math.clamp(lo, self._min, self._max)
	hi = math.clamp(hi, lo, self._max)
	if lo == self._lo and hi == self._hi then return end
	self._lo, self._hi = lo, hi
	local pLo = (lo - self._min) / (self._max - self._min)
	local pHi = (hi - self._min) / (self._max - self._min)
	self._fill.Size = UDim2.fromScale(pHi - pLo, 1)
	self._fill.Position = UDim2.fromScale(pLo, 0)
	self._loH.Position = UDim2.fromScale(pLo, 0.5)
	self._hiH.Position = UDim2.fromScale(pHi, 0.5)
	self.Changed:Fire(lo, hi)
end
function Class:range()    return self._lo, self._hi end
function Class:instance() return self._root end
function Class:Destroy()  self._maid:Destroy(); self._root:Destroy() end

return RangeSlider
