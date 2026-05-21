--!nonstrict
-- UI/SegmentedControl: pill-shaped tab strip (radio-like, iOS-style).
--
-- local sc = SegmentedControl.new(parent, {
--   options = { { id = "1d", label = "1D" }, { id = "1w", label = "1W" }, { id = "1m", label = "1M" } },
--   value = "1w",
--   size = UDim2.fromOffset(180, 30),
--   onChange = function(id) end,
-- })
-- sc:setValue("1m"); sc:value()

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)
local Signal = require(Packages.Signal)
local Maid   = require(Packages.Maid)

local SegmentedControl = {}
local Class = {}
Class.__index = Class

function SegmentedControl.new(parent, opts)
	opts = opts or {}
	assert(type(opts.options) == "table" and #opts.options > 0,
		"SegmentedControl.new: opts.options required (non-empty array)")
	local root = UI.Frame{
		Size = opts.size or UDim2.fromOffset(180, 30),
		Position = opts.position or UDim2.fromOffset(0, 0),
		BackgroundColor3 = Theme.color("panelAlt"),
		UI.Corner(999),
		UI.Padding(3),
	}
	-- Sliding pill indicator
	local n = #opts.options
	local indicator = UI.Frame{
		Size = UDim2.new(1/n, -2, 1, 0),
		Position = UDim2.fromScale(0, 0),
		BackgroundColor3 = Theme.color("accent"),
		UI.Corner(999),
	}
	indicator.Parent = root
	root.Parent = parent

	local self = setmetatable({
		_root = root, _indicator = indicator,
		_buttons = {}, _options = opts.options,
		_value = opts.value or opts.options[1].id,
		_maid = Maid.new(),
		Changed = Signal.new(),
	}, Class)

	for i, o in ipairs(opts.options) do
		local b = UI.Button{
			Text = o.label,
			Size = UDim2.new(1/n, 0, 1, 0),
			Position = UDim2.fromScale((i-1)/n, 0),
			BackgroundTransparency = 1,
			AutoButtonColor = false,
			TextColor3 = o.id == self._value and Color3.new(1,1,1) or Theme.color("muted"),
			Font = Theme.font("body"), TextSize = 13,
			ZIndex = 2,
		}
		b.Parent = root
		self._buttons[o.id] = b
		self._maid:Give(b.Activated:Connect(function()
			self:setValue(o.id)
			if opts.onChange then opts.onChange(o.id) end
		end))
	end
	return self
end

function Class:setValue(id)
	if id == self._value then return end
	local oldId = self._value
	self._value = id
	-- Find index
	local idx
	for i, o in ipairs(self._options) do if o.id == id then idx = i; break end end
	if not idx then return end
	local n = #self._options
	Motion.tween(self._indicator, { Position = UDim2.fromScale((idx-1)/n, 0) }, { 0.25, "Quint", "Out" })
	if self._buttons[oldId] then self._buttons[oldId].TextColor3 = Theme.color("muted") end
	if self._buttons[id]    then self._buttons[id].TextColor3    = Color3.new(1, 1, 1) end
	self.Changed:Fire(id)
end
function Class:value() return self._value end
function Class:instance() return self._root end
function Class:Destroy() self._maid:Destroy(); self._root:Destroy() end

return SegmentedControl
