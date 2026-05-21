--!nonstrict
-- UI/Chip: pill-shaped tag with optional icon, count, and dismiss button.
--
-- local c = Chip.new(parent, {
--   label = "Mythic", icon = "rbxassetid://...",
--   color = nil,                      -- override theme accent
--   dismissable = true,
--   onClick    = function() end,
--   onDismiss  = function() end,
-- })
-- c:setLabel("Epic")
-- c.Clicked:Connect(function() end)

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Signal = require(Packages.Signal)
local Maid   = require(Packages.Maid)

local Chip = {}
local Class = {}
Class.__index = Class

function Chip.new(parent, opts)
	opts = opts or {}
	local color = opts.color or Theme.color("accentDk")

	local root = UI.ImageButton{
		Size = opts.size or UDim2.fromOffset(96, 26),
		Position = opts.position or UDim2.fromOffset(0, 0),
		BackgroundColor3 = color,
		AutoButtonColor = false,
		AutomaticSize = Enum.AutomaticSize.X,
		UI.Corner(999),
		UI.Padding({ left = 10, right = opts.dismissable and 6 or 10 }),
	}
	local list = Instance.new("UIListLayout", root)
	list.FillDirection = Enum.FillDirection.Horizontal
	list.VerticalAlignment = Enum.VerticalAlignment.Center
	list.Padding = UDim.new(0, 6)

	if opts.icon then
		UI.Image{
			Image = opts.icon, Size = UDim2.fromOffset(16, 16),
			LayoutOrder = 1,
		}.Parent = root
	end
	local label = UI.Text{
		Text = opts.label or "",
		AutomaticSize = Enum.AutomaticSize.X,
		Size = UDim2.new(0, 0, 1, 0),
		TextColor3 = Color3.new(1, 1, 1),
		Font = Theme.font("body"), TextSize = 13,
		LayoutOrder = 2,
	}
	label.Parent = root

	local self = setmetatable({
		_root = root, _label = label, _maid = Maid.new(),
		Clicked = Signal.new(), Dismissed = Signal.new(),
	}, Class)

	if opts.dismissable then
		local x = UI.Button{
			Text = "✕", Size = UDim2.fromOffset(18, 18),
			BackgroundTransparency = 1,
			TextColor3 = Color3.new(1, 1, 1), TextSize = 12,
			Font = Theme.font("body"),
			LayoutOrder = 3,
		}
		x.Parent = root
		self._maid:Give(x.Activated:Connect(function()
			if opts.onDismiss then opts.onDismiss() end
			self.Dismissed:Fire()
			self:Destroy()
		end))
	end
	self._maid:Give(root.Activated:Connect(function()
		if opts.onClick then opts.onClick() end
		self.Clicked:Fire()
	end))
	root.Parent = parent
	return self
end

function Class:setLabel(t) self._label.Text = t end
function Class:instance() return self._root end
function Class:Destroy() self._maid:Destroy(); self._root:Destroy() end

return Chip
