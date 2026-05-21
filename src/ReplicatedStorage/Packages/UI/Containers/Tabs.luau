--!nonstrict
-- UI/Tabs: horizontal tab strip controller with animated underline.
-- It is *not* a page system — the consumer wires `onChange` to switch panes.
--
-- local strip = Tabs.mount(parentFrame, {
--   tabs    = { { id = "Drills", label = "Drills" }, { id = "Boosts", label = "Boosts" } },
--   initial = "Drills",
--   onChange = function(id) end,
--   height   = 36,       -- optional
--   spacing  = 16,       -- optional, gap between tabs
-- })
-- strip:select("Boosts")
-- strip:setLabel("Drills", "Drills (3)")
-- strip:current()    -- -> "Boosts"
-- strip:Destroy()

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)

local Tabs = {}
local Strip = {}
Strip.__index = Strip

function Tabs.mount(parent: Instance, opts)
	assert(typeof(parent) == "Instance", "Tabs.mount: parent required")
	opts = opts or {}
	local height  = opts.height or 36
	local spacing = opts.spacing or 16

	local root = UI.Frame{
		Name = "_Tabs",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 0, height),
	}

	local row = UI.Frame{
		Name = "Row",
		BackgroundTransparency = 1,
		Size = UDim2.new(1, 0, 1, -3),
	}
	row.Parent = root
	local list = Instance.new("UIListLayout", row)
	list.FillDirection = Enum.FillDirection.Horizontal
	list.Padding = UDim.new(0, spacing)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.VerticalAlignment = Enum.VerticalAlignment.Center
	list.HorizontalAlignment = Enum.HorizontalAlignment.Left

	local underline = UI.Frame{
		Name = "Underline",
		Size = UDim2.fromOffset(0, 3),
		Position = UDim2.new(0, 0, 1, -3),
		BackgroundColor3 = Theme.color("accent"),
		BorderSizePixel = 0,
		UI.Corner(2),
	}
	underline.Parent = root

	root.Parent = parent

	local self = setmetatable({
		_root      = root,
		_row       = row,
		_underline = underline,
		_buttons   = {},   -- id -> button
		_order     = {},   -- list of ids in display order
		_onChange  = opts.onChange,
		_current   = nil,
		_tween     = nil,
	}, Strip)

	for i, tab in ipairs(opts.tabs or {}) do
		self:_addTab(tab.id, tab.label, i)
	end

	local initial = opts.initial or (opts.tabs and opts.tabs[1] and opts.tabs[1].id)
	if initial then
		-- Defer one frame so the layout has actual positions/sizes.
		task.defer(function()
			if self._root.Parent then self:select(initial, true) end
		end)
	end

	return self
end

function Strip:_addTab(id, label, order)
	local btn = UI.Button{
		Name = "Tab_" .. tostring(id),
		Text = label or tostring(id),
		BackgroundTransparency = 1,
		TextColor3 = Theme.color("muted"),
		Font = Theme.font("body"),
		TextSize = Theme.size("body"),
		LayoutOrder = order,
		Size = UDim2.new(0, math.max(60, #(label or tostring(id)) * 10 + 16), 1, 0),
	}
	btn.Parent = self._row
	btn.Activated:Connect(function() self:select(id) end)
	self._buttons[id] = btn
	table.insert(self._order, id)
end

function Strip:_updateUnderline(id, instant)
	local btn = self._buttons[id]
	if not btn then return end
	local pos = UDim2.new(0, btn.AbsolutePosition.X - self._root.AbsolutePosition.X, 1, -3)
	local size = UDim2.fromOffset(btn.AbsoluteSize.X, 3)
	if self._tween then self._tween:cancel() end
	if instant then
		self._underline.Position = pos
		self._underline.Size = size
	else
		self._tween = Motion.tween(self._underline, {
			Position = pos,
			Size = size,
		}, { 0.22, "Quint", "Out" })
	end
end

function Strip:_updateColors()
	for id, btn in pairs(self._buttons) do
		btn.TextColor3 = (id == self._current) and Theme.color("text") or Theme.color("muted")
	end
end

function Strip:select(id, instant)
	if not self._buttons[id] then return end
	if self._current == id then return end
	self._current = id
	self:_updateColors()
	self:_updateUnderline(id, instant)
	if self._onChange then task.spawn(self._onChange, id) end
end

function Strip:current() return self._current end

function Strip:setLabel(id, label)
	local btn = self._buttons[id]
	if not btn then return end
	btn.Text = label
	btn.Size = UDim2.new(0, math.max(60, #label * 10 + 16), 1, 0)
	if self._current == id then
		task.defer(function() if self._root.Parent then self:_updateUnderline(id, true) end end)
	end
end

function Strip:Destroy()
	if self._tween then self._tween:cancel(); self._tween = nil end
	if self._root then self._root:Destroy() end
	self._buttons = {}
end

return Tabs
