--!nonstrict
-- UI/Radio: radio-button group. Only one option selected at a time.
--
-- local r = Radio.new(parent, {
--   options = { { id = "easy", label = "Easy" }, { id = "hard", label = "Hard" } },
--   value = "easy",
--   layout = "Vertical",        -- "Vertical" | "Horizontal"
--   onChange = function(id) end,
-- })
-- r:setValue("hard"); r:value() -> "hard"

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)
local Signal = require(Packages.Signal)
local Maid   = require(Packages.Maid)

local Radio = {}
local Class = {}
Class.__index = Class

function Radio.new(parent, opts)
	opts = opts or {}
	assert(type(opts.options) == "table" and #opts.options > 0,
		"Radio.new: opts.options required (non-empty array)")
	local root = UI.Frame{
		Size = opts.size or UDim2.new(1, 0, 0, 24 * #opts.options),
		Position = opts.position or UDim2.fromOffset(0, 0),
		BackgroundTransparency = 1,
	}
	local list = Instance.new("UIListLayout", root)
	list.FillDirection = opts.layout == "Horizontal" and Enum.FillDirection.Horizontal or Enum.FillDirection.Vertical
	list.Padding = UDim.new(0, 6)
	root.Parent = parent

	local self = setmetatable({
		_root = root, _options = {},
		_value = opts.value,
		_maid = Maid.new(),
		Changed = Signal.new(),
	}, Class)

	for _, o in ipairs(opts.options) do
		local row = UI.ImageButton{
			Name = o.id, Size = opts.layout == "Horizontal" and UDim2.fromOffset(100, 24) or UDim2.new(1, 0, 0, 24),
			BackgroundTransparency = 1,
			AutoButtonColor = false,
		}
		local outer = UI.Frame{
			Size = UDim2.fromOffset(18, 18),
			AnchorPoint = Vector2.new(0, 0.5),
			Position = UDim2.new(0, 0, 0.5, 0),
			BackgroundTransparency = 1,
			UI.Corner(999),
			UI.Stroke(2, Theme.color(self._value == o.id and "accent" or "stroke")),
		}
		outer.Parent = row
		local inner = UI.Frame{
			Size = UDim2.fromOffset(10, 10),
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			BackgroundColor3 = Theme.color("accent"),
			BackgroundTransparency = self._value == o.id and 0 or 1,
			UI.Corner(999),
		}
		inner.Parent = outer
		UI.Text{
			Text = o.label, Position = UDim2.fromOffset(26, 0),
			Size = UDim2.new(1, -26, 1, 0),
			TextColor3 = Theme.color("text"),
			Font = Theme.font("body"), TextSize = 14,
			TextXAlignment = Enum.TextXAlignment.Left,
		}.Parent = row
		row.Parent = root
		self._options[o.id] = { row = row, outer = outer, inner = inner }
		self._maid:Give(row.Activated:Connect(function()
			self:setValue(o.id)
			if opts.onChange then opts.onChange(o.id) end
		end))
	end
	return self
end

function Class:setValue(id)
	if id == self._value then return end
	local old = self._value
	self._value = id
	if old and self._options[old] then
		local o = self._options[old]
		Motion.tween(o.outer:FindFirstChildOfClass("UIStroke"), { Color = Theme.color("stroke") }, Theme.ease("hover"))
		Motion.tween(o.inner, { BackgroundTransparency = 1 }, Theme.ease("hover"))
	end
	if self._options[id] then
		local o = self._options[id]
		Motion.tween(o.outer:FindFirstChildOfClass("UIStroke"), { Color = Theme.color("accent") }, Theme.ease("hover"))
		Motion.tween(o.inner, { BackgroundTransparency = 0 }, Theme.ease("hover"))
	end
	self.Changed:Fire(id)
end
function Class:value() return self._value end
function Class:instance() return self._root end
function Class:Destroy() self._maid:Destroy(); self._root:Destroy() end

return Radio
