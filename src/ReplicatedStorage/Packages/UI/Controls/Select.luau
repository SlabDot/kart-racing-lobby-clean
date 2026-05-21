--!nonstrict
-- UI/Select: dropdown that opens a list of options. Single-select.
--
-- local sel = Select.new(parent, {
--   options = { { id = "1080p", label = "1080p" }, { id = "720p", label = "720p" } },
--   value = "1080p",
--   placeholder = "Resolution",
--   size = UDim2.fromOffset(180, 36),
--   onChange = function(id) end,
-- })
-- sel:setOptions({...}); sel:setValue("720p"); sel:value()

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)
local Signal = require(Packages.Signal)
local Maid   = require(Packages.Maid)

local Select = {}
local Class  = {}
Class.__index = Class

local function labelFor(opts, id)
	for _, o in ipairs(opts) do if o.id == id then return o.label end end
	return nil
end

function Select.new(parent, opts)
	opts = opts or {}
	local root = UI.ImageButton{
		Size = opts.size or UDim2.fromOffset(180, 36),
		Position = opts.position or UDim2.fromOffset(0, 0),
		BackgroundColor3 = Theme.color("panelAlt"),
		AutoButtonColor = false,
		UI.Corner(6),
		UI.Stroke(1, Theme.color("stroke")),
		UI.Padding({ left = 10, right = 10 }),
	}
	local label = UI.Text{
		Text = labelFor(opts.options or {}, opts.value) or opts.placeholder or "Select...",
		Size = UDim2.new(1, -20, 1, 0),
		TextColor3 = Theme.color("text"),
		Font = Theme.font("body"), TextSize = 14,
		TextXAlignment = Enum.TextXAlignment.Left,
	}
	label.Parent = root
	local chevron = UI.Text{
		Text = "▼", Size = UDim2.fromOffset(20, 20),
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, 0, 0.5, 0),
		TextColor3 = Theme.color("muted"), TextSize = 10,
	}
	chevron.Parent = root
	root.Parent = parent

	local self = setmetatable({
		_root = root, _label = label, _chevron = chevron,
		_options = opts.options or {},
		_value = opts.value,
		_open = false, _menu = nil,
		_placeholder = opts.placeholder or "Select...",
		_maid = Maid.new(),
		Changed = Signal.new(),
	}, Class)

	self._maid:Give(root.Activated:Connect(function()
		if self._open then self:close() else self:open() end
		if opts.onClick then opts.onClick() end
	end))
	return self
end

function Class:open()
	if self._open then return end
	self._open = true
	Motion.tween(self._chevron, { Rotation = 180 }, Theme.ease("hover"))

	local screenGui = self._root:FindFirstAncestorWhichIsA("ScreenGui")
	local menu = UI.Frame{
		Name = "_SelectMenu",
		Size = UDim2.fromOffset(self._root.AbsoluteSize.X, math.min(#self._options * 28 + 4, 220)),
		Position = UDim2.fromOffset(self._root.AbsolutePosition.X, self._root.AbsolutePosition.Y + self._root.AbsoluteSize.Y + 2),
		BackgroundColor3 = Theme.color("panel"),
		ZIndex = 9999,
		UI.Corner(6),
		UI.Stroke(1, Theme.color("stroke")),
	}
	local scroll = Instance.new("ScrollingFrame")
	scroll.Size = UDim2.new(1, -4, 1, -4)
	scroll.Position = UDim2.fromOffset(2, 2)
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.ScrollBarThickness = 3
	scroll.CanvasSize = UDim2.fromScale(0, 0)
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.Parent = menu
	local list = Instance.new("UIListLayout", scroll)
	list.Padding = UDim.new(0, 2)
	for _, o in ipairs(self._options) do
		local item = UI.Button{
			Text = o.label,
			Size = UDim2.new(1, 0, 0, 26),
			BackgroundColor3 = o.id == self._value and Theme.color("accentDk") or Color3.fromRGB(0,0,0),
			BackgroundTransparency = o.id == self._value and 0 or 1,
			TextColor3 = Theme.color("text"),
			TextSize = 13,
			Font = Theme.font("body"),
			TextXAlignment = Enum.TextXAlignment.Left,
			UI.Padding({ left = 8, right = 8 }),
			UI.Corner(4),
		}
		item.Parent = scroll
		item.Activated:Connect(function()
			self:setValue(o.id)
			self:close()
		end)
	end
	menu.Parent = screenGui or self._root.Parent
	self._menu = menu
end

function Class:close()
	if not self._open then return end
	self._open = false
	Motion.tween(self._chevron, { Rotation = 0 }, Theme.ease("hover"))
	if self._menu then self._menu:Destroy(); self._menu = nil end
end

function Class:setValue(id)
	if id == self._value then return end
	self._value = id
	self._label.Text = labelFor(self._options, id) or self._placeholder
	self.Changed:Fire(id)
end
function Class:value() return self._value end
function Class:setOptions(opts) self._options = opts; self._label.Text = labelFor(opts, self._value) or self._placeholder end
function Class:instance() return self._root end
function Class:Destroy() self._maid:Destroy(); self:close(); self._root:Destroy() end

return Select
