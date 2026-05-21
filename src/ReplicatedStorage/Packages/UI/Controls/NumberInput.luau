--!nonstrict
-- UI/NumberInput: numeric input with +/- spinner buttons. Clamped, stepped,
-- supports integer or decimal modes.
--
-- local n = NumberInput.new(parent, {
--   value = 5, min = 0, max = 99, step = 1, integer = true,
--   size = UDim2.fromOffset(180, 36),
--   onChange = function(v) end,
-- })
-- n:setValue(10); n:value() -> 10

local RS = game:GetService("ReplicatedStorage")
local Packages = RS:WaitForChild("Packages")
local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Signal = require(Packages.Signal)
local Maid   = require(Packages.Maid)

local NumberInput = {}
local Class = {}
Class.__index = Class

function NumberInput.new(parent, opts)
	opts = opts or {}
	local mn = opts.min or -math.huge
	local mx = opts.max or math.huge
	local step = opts.step or 1
	local integer = opts.integer ~= false
	local v = math.clamp(opts.value or 0, mn, mx)

	local root = UI.Frame{
		Size = opts.size or UDim2.fromOffset(180, 36),
		Position = opts.position or UDim2.fromOffset(0, 0),
		BackgroundColor3 = Theme.color("panelAlt"),
		UI.Corner(6),
		UI.Stroke(1, Theme.color("stroke")),
	}

	local function makeBtn(text, posX, anchorX)
		local b = UI.Button{
			Text = text,
			Size = UDim2.new(0, 36, 1, 0),
			AnchorPoint = Vector2.new(anchorX, 0),
			Position = UDim2.new(posX, 0, 0, 0),
			BackgroundTransparency = 1,
			AutoButtonColor = false,
			TextColor3 = Theme.color("text"),
			Font = Theme.font("body"), TextSize = 18,
		}
		b.Parent = root
		return b
	end
	local minus = makeBtn("−", 0, 0)
	local plus  = makeBtn("+", 1, 1)

	local box = Instance.new("TextBox")
	box.BackgroundTransparency = 1
	box.Size = UDim2.new(1, -72, 1, 0)
	box.Position = UDim2.fromOffset(36, 0)
	box.Text = tostring(v)
	box.Font = Enum.Font.GothamMedium
	box.TextSize = 15
	box.TextColor3 = Theme.color("text")
	box.TextXAlignment = Enum.TextXAlignment.Center
	box.ClearTextOnFocus = false
	box.Parent = root

	root.Parent = parent

	local self = setmetatable({
		_root = root, _box = box, _btnPlus = plus, _btnMinus = minus,
		_value = v, _min = mn, _max = mx, _step = step, _integer = integer,
		_maid = Maid.new(),
		Changed = Signal.new(),
	}, Class)

	local function commit(newV)
		newV = math.clamp(newV, self._min, self._max)
		if self._integer then newV = math.floor(newV + 0.5) end
		if newV == self._value then return end
		self._value = newV
		self._box.Text = tostring(self._integer and newV or newV)
		self.Changed:Fire(newV)
		if opts.onChange then opts.onChange(newV) end
	end

	self._maid:Give(plus.Activated:Connect(function()  commit(self._value + self._step) end))
	self._maid:Give(minus.Activated:Connect(function() commit(self._value - self._step) end))
	self._maid:Give(box.FocusLost:Connect(function()
		local parsed = tonumber(box.Text)
		if parsed then commit(parsed) else box.Text = tostring(self._value) end
	end))
	return self
end

function Class:setValue(v)
	v = math.clamp(v, self._min, self._max)
	if self._integer then v = math.floor(v + 0.5) end
	if v == self._value then return end
	self._value = v
	self._box.Text = tostring(v)
	self.Changed:Fire(v)
end
function Class:value() return self._value end
function Class:instance() return self._root end
function Class:Destroy() self._maid:Destroy(); self._root:Destroy() end

return NumberInput
