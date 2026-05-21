--!nonstrict
-- UI/Slider: drag-handle slider with min/max/step and live value label.
--
-- local s = Slider.new(parent, {
--   min = 0, max = 1, step = 0.05, value = 0.5,
--   size = UDim2.fromOffset(220, 28),
--   showLabel = true,
--   format = function(v) return string.format("%d%%", v*100) end,
--   onChange = function(v) end,
-- })
-- s:setValue(0.75); s:value() -> 0.75
-- s.Changed:Connect(function(v) end)

local UserInputService = game:GetService("UserInputService")
local RunService       = game:GetService("RunService")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Signal = require(Packages.Signal)
local Maid   = require(Packages.Maid)

local Slider = {}
local Class  = {}
Class.__index = Class

local function snap(v, step) return step and math.floor(v / step + 0.5) * step or v end

function Slider.new(parent, opts)
	opts = opts or {}
	local min, max = opts.min or 0, opts.max or 1
	local value = math.clamp(opts.value or min, min, max)
	local step = opts.step

	local root = UI.Frame{
		Size = opts.size or UDim2.fromOffset(220, 28),
		BackgroundTransparency = 1,
		Position = opts.position or UDim2.fromOffset(0, 0),
	}

	local track = UI.Frame{
		Size = UDim2.new(1, opts.showLabel and -52 or 0, 0, 6),
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 0, 0.5, 0),
		BackgroundColor3 = Theme.color("stroke"),
		UI.Corner(3),
	}
	track.Parent = root

	local fill = UI.Frame{
		Size = UDim2.fromScale((value - min) / (max - min), 1),
		BackgroundColor3 = Theme.color("accent"),
		UI.Corner(3),
	}
	fill.Parent = track

	local handle = UI.Frame{
		Size = UDim2.fromOffset(18, 18),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale((value - min) / (max - min), 0.5),
		BackgroundColor3 = Theme.color("text"),
		ZIndex = 2,
		UI.Corner(9),
		UI.Stroke(2, Theme.color("accent")),
	}
	handle.Parent = track

	local label
	if opts.showLabel then
		label = UI.Text{
			Text = (opts.format or tostring)(value),
			Size = UDim2.new(0, 48, 1, 0),
			AnchorPoint = Vector2.new(1, 0.5),
			Position = UDim2.new(1, 0, 0.5, 0),
			TextColor3 = Theme.color("text"),
			Font = Theme.font("mono"), TextSize = 13,
			TextXAlignment = Enum.TextXAlignment.Right,
		}
		label.Parent = root
	end

	root.Parent = parent

	local self = setmetatable({
		_root = root, _track = track, _fill = fill, _handle = handle, _label = label,
		_min = min, _max = max, _step = step, _value = value,
		_format = opts.format or tostring,
		_maid = Maid.new(),
		_dragging = false,
		Changed = Signal.new(),
	}, Class)

	local function updateFromPos(absX)
		local trackPos = track.AbsolutePosition.X
		local trackSize = track.AbsoluteSize.X
		local pct = math.clamp((absX - trackPos) / trackSize, 0, 1)
		local v = min + (max - min) * pct
		v = snap(v, step)
		self:setValue(v)
		if opts.onChange then opts.onChange(self._value) end
	end

	-- Use a single module-level "active slider" reference so two sliders on
	-- screen never fight over the same global mouse-move event.
	self._maid:Give(handle.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			Slider._active = self
		end
	end))
	self._maid:Give(track.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			updateFromPos(input.Position.X)
			Slider._active = self
		end
	end))
	return self
end

-- Bind the shared global handlers ONCE per session
if not Slider._bound then
	Slider._bound = true
	UserInputService.InputEnded:Connect(function(input)
		if Slider._active == nil then return end
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			Slider._active = nil
		end
	end)
	UserInputService.InputChanged:Connect(function(input)
		local s = Slider._active
		if s == nil then return end
		if input.UserInputType == Enum.UserInputType.MouseMovement or input.UserInputType == Enum.UserInputType.Touch then
			-- Recompute from track abs pos using the active slider's _track
			local track = s._track
			local trackPos = track.AbsolutePosition.X
			local trackSize = track.AbsoluteSize.X
			if trackSize <= 0 then return end
			local pct = math.clamp((input.Position.X - trackPos) / trackSize, 0, 1)
			local v = s._min + (s._max - s._min) * pct
			if s._step then v = math.floor(v / s._step + 0.5) * s._step end
			s:setValue(v)
		end
	end)
end

function Class:setValue(v)
	v = math.clamp(v, self._min, self._max)
	if v == self._value then return end
	self._value = v
	local pct = (v - self._min) / (self._max - self._min)
	self._fill.Size = UDim2.fromScale(pct, 1)
	self._handle.Position = UDim2.fromScale(pct, 0.5)
	if self._label then self._label.Text = self._format(v) end
	self.Changed:Fire(v)
end
function Class:value() return self._value end
function Class:setRange(min, max) self._min, self._max = min, max; self:setValue(self._value) end
function Class:instance() return self._root end
function Class:Destroy() self._maid:Destroy(); self._root:Destroy() end

return Slider
