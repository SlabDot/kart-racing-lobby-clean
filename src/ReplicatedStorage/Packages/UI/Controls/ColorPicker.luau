--!nonstrict
-- UI/ColorPicker: HSV color picker. Hue slider + SV square.
--
-- local cp = ColorPicker.new(parent, {
--   value = Color3.fromRGB(255, 100, 100),
--   size = UDim2.fromOffset(220, 240),
--   onChange = function(color) end,
-- })
-- cp:setValue(Color3.new(0, 1, 0)); cp:value()

local UserInputService = game:GetService("UserInputService")

local RS = game:GetService("ReplicatedStorage")
local Packages = RS:WaitForChild("Packages")
local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Signal = require(Packages.Signal)
local Maid   = require(Packages.Maid)

local ColorPicker = {}
local Class = {}
Class.__index = Class

local function hueToColor(h)
	return Color3.fromHSV(h, 1, 1)
end

function ColorPicker.new(parent, opts)
	opts = opts or {}
	local initial = opts.value or Color3.new(1, 1, 1)
	local h, s, v = initial:ToHSV()

	local root = UI.Frame{
		Size = opts.size or UDim2.fromOffset(220, 240),
		Position = opts.position or UDim2.fromOffset(0, 0),
		BackgroundColor3 = Theme.color("panel"),
		UI.Corner(8),
		UI.Padding(8),
	}

	-- SV square (saturation x, value y inverted)
	local svSquare = UI.Frame{
		Size = UDim2.new(1, 0, 1, -50),
		BackgroundColor3 = hueToColor(h),
	}
	UI.Corner(6).Parent = svSquare
	-- Saturation gradient (white → transparent left to right)
	local satGrad = Instance.new("UIGradient", svSquare)
	satGrad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.new(1, 1, 1)),
		ColorSequenceKeypoint.new(1, hueToColor(h)),
	})
	-- Value overlay (black at bottom)
	local valOverlay = UI.Frame{ Size = UDim2.fromScale(1, 1), BackgroundColor3 = Color3.new(0, 0, 0), BackgroundTransparency = 1 }
	UI.Corner(6).Parent = valOverlay
	local valGrad = Instance.new("UIGradient", valOverlay)
	valGrad.Color = ColorSequence.new(Color3.new(0,0,0))
	valGrad.Transparency = NumberSequence.new({ NumberSequenceKeypoint.new(0, 1), NumberSequenceKeypoint.new(1, 0) })
	valGrad.Rotation = 90
	valOverlay.Parent = svSquare
	-- Cursor dot
	local svCursor = UI.Frame{
		Size = UDim2.fromOffset(12, 12),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(s, 1 - v),
		BackgroundTransparency = 1,
		UI.Stroke(2, Color3.new(1, 1, 1)),
	}
	UI.Corner(999).Parent = svCursor
	svCursor.Parent = svSquare
	svSquare.Parent = root

	-- Hue strip
	local hueStrip = UI.Frame{
		Size = UDim2.new(1, 0, 0, 18),
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 0, 1, -24),
	}
	UI.Corner(9).Parent = hueStrip
	local hueGrad = Instance.new("UIGradient", hueStrip)
	hueGrad.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, Color3.fromHSV(0, 1, 1)),
		ColorSequenceKeypoint.new(1/6, Color3.fromHSV(1/6, 1, 1)),
		ColorSequenceKeypoint.new(2/6, Color3.fromHSV(2/6, 1, 1)),
		ColorSequenceKeypoint.new(3/6, Color3.fromHSV(3/6, 1, 1)),
		ColorSequenceKeypoint.new(4/6, Color3.fromHSV(4/6, 1, 1)),
		ColorSequenceKeypoint.new(5/6, Color3.fromHSV(5/6, 1, 1)),
		ColorSequenceKeypoint.new(1, Color3.fromHSV(1, 1, 1)),
	})
	local hueCursor = UI.Frame{
		Size = UDim2.fromOffset(6, 22),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(h, 0.5),
		BackgroundColor3 = Color3.new(1, 1, 1),
		UI.Corner(3),
	}
	hueCursor.Parent = hueStrip
	hueStrip.Parent = root

	-- Color preview swatch
	local preview = UI.Frame{
		Size = UDim2.new(0, 24, 0, 18),
		AnchorPoint = Vector2.new(1, 1),
		Position = UDim2.new(1, 0, 1, 0),
		BackgroundColor3 = initial,
		UI.Corner(4),
		UI.Stroke(1, Theme.color("stroke")),
	}
	preview.Parent = root

	root.Parent = parent

	local self = setmetatable({
		_root = root, _svSquare = svSquare, _svCursor = svCursor,
		_hueStrip = hueStrip, _hueCursor = hueCursor, _preview = preview,
		_satGrad = satGrad,
		_h = h, _s = s, _v = v,
		_dragging = nil,
		_maid = Maid.new(),
		Changed = Signal.new(),
	}, Class)

	local function recolor()
		local c = Color3.fromHSV(self._h, self._s, self._v)
		self._preview.BackgroundColor3 = c
		self._svSquare.BackgroundColor3 = hueToColor(self._h)
		self._satGrad.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.new(1, 1, 1)),
			ColorSequenceKeypoint.new(1, hueToColor(self._h)),
		})
		self._svCursor.Position = UDim2.fromScale(self._s, 1 - self._v)
		self._hueCursor.Position = UDim2.fromScale(self._h, 0.5)
		self.Changed:Fire(c)
		if opts.onChange then opts.onChange(c) end
	end

	self._maid:Give(svSquare.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			ColorPicker._active = self; self._dragging = "sv"
		end
	end))
	self._maid:Give(hueStrip.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			ColorPicker._active = self; self._dragging = "hue"
		end
	end))
	self._recolor = recolor
	return self
end

if not ColorPicker._bound then
	ColorPicker._bound = true
	UserInputService.InputEnded:Connect(function(input)
		if ColorPicker._active and (input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch) then
			ColorPicker._active._dragging = nil
			ColorPicker._active = nil
		end
	end)
	UserInputService.InputChanged:Connect(function(input)
		local s = ColorPicker._active
		if not s or not s._dragging then return end
		if input.UserInputType ~= Enum.UserInputType.MouseMovement and input.UserInputType ~= Enum.UserInputType.Touch then return end
		if s._dragging == "sv" then
			local pos = s._svSquare.AbsolutePosition; local size = s._svSquare.AbsoluteSize
			if size.X <= 0 or size.Y <= 0 then return end
			s._s = math.clamp((input.Position.X - pos.X) / size.X, 0, 1)
			s._v = 1 - math.clamp((input.Position.Y - pos.Y) / size.Y, 0, 1)
		else
			local pos = s._hueStrip.AbsolutePosition; local size = s._hueStrip.AbsoluteSize
			if size.X <= 0 then return end
			s._h = math.clamp((input.Position.X - pos.X) / size.X, 0, 1)
		end
		s._recolor()
	end)
end

function Class:setValue(c)
	self._h, self._s, self._v = c:ToHSV()
	self._recolor()
end
function Class:value()    return Color3.fromHSV(self._h, self._s, self._v) end
function Class:instance() return self._root end
function Class:Destroy()  self._maid:Destroy(); self._root:Destroy() end

return ColorPicker
