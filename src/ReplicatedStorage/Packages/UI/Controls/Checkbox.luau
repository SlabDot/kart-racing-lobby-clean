--!nonstrict
-- UI/Checkbox: themed checkbox with optional label.
--
-- local cb = Checkbox.new(parent, {
--   value = false, label = "Remember me",
--   onChange = function(v) end,
-- })
-- cb:setValue(true); cb:value()
-- cb.Changed:Connect(function(v) end)

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)
local Signal = require(Packages.Signal)
local Maid   = require(Packages.Maid)

local Checkbox = {}
local Class    = {}
Class.__index  = Class

local CHECK_ICON = "rbxasset://textures/ui/Controls/checkmark.png"

function Checkbox.new(parent, opts)
	opts = opts or {}
	local value = opts.value == true

	local row = UI.ImageButton{
		Size = opts.size or UDim2.new(0, 200, 0, 24),
		Position = opts.position or UDim2.fromOffset(0, 0),
		BackgroundTransparency = 1,
		AutoButtonColor = false,
	}
	local box = UI.Frame{
		Size = UDim2.fromOffset(20, 20),
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 0, 0.5, 0),
		BackgroundColor3 = value and Theme.color("accent") or Theme.color("panelAlt"),
		UI.Corner(4),
		UI.Stroke(1, Theme.color("stroke")),
	}
	box.Parent = row
	local check = UI.Image{
		Image = CHECK_ICON, Size = UDim2.fromScale(0.8, 0.8),
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.fromScale(0.5, 0.5),
		ImageColor3 = Color3.new(1, 1, 1),
		ImageTransparency = value and 0 or 1,
	}
	check.Parent = box
	if opts.label then
		UI.Text{
			Text = opts.label,
			Position = UDim2.fromOffset(28, 0),
			Size = UDim2.new(1, -28, 1, 0),
			TextColor3 = Theme.color("text"),
			Font = Theme.font("body"), TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
		}.Parent = row
	end
	row.Parent = parent

	local self = setmetatable({
		_row = row, _box = box, _check = check, _value = value,
		_maid = Maid.new(),
		Changed = Signal.new(),
	}, Class)

	self._maid:Give(row.Activated:Connect(function()
		self:setValue(not self._value)
		if opts.onChange then opts.onChange(self._value) end
	end))
	return self
end

function Class:setValue(v)
	if v == self._value then return end
	self._value = v
	Motion.tween(self._box,   { BackgroundColor3 = v and Theme.color("accent") or Theme.color("panelAlt") }, Theme.ease("hover"))
	Motion.tween(self._check, { ImageTransparency = v and 0 or 1 }, Theme.ease("hover"))
	self.Changed:Fire(v)
end
function Class:value() return self._value end
function Class:instance() return self._row end
function Class:Destroy() self._maid:Destroy(); self._row:Destroy() end

return Checkbox
