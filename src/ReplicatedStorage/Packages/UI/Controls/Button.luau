--!nonstrict
-- UI/Button: button with named variants (Primary/Secondary/Ghost/Danger/Icon).
-- Themed color states, hover/press tween, icon + text combo, loading state.
--
-- local btn = Button.new(parent, {
--   text = "Buy", variant = "Primary",        -- "Primary"|"Secondary"|"Ghost"|"Danger"|"Icon"
--   icon = "rbxassetid://...", iconSide = "Left",
--   size = UDim2.fromOffset(120, 36),
--   onClick = function() end,
--   disabled = false, loading = false,
-- })
-- btn:setText("Buying..."); btn:setLoading(true); btn:setDisabled(true)
-- btn.Clicked:Connect(function() end)
-- btn:Destroy()

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)
local Signal = require(Packages.Signal)
local Maid   = require(Packages.Maid)

local Button = {}
local Class = {}
Class.__index = Class

local VARIANT = {
	Primary   = { bg = "accent",  text = "text",  hover = "accentDk", stroke = nil },
	Secondary = { bg = "panelAlt",text = "text",  hover = "panel",    stroke = "stroke" },
	Ghost     = { bg = nil,       text = "accent",hover = "panelAlt", stroke = nil },
	Danger    = { bg = "danger",  text = "text",  hover = "accentDk", stroke = nil },
	Icon      = { bg = "panelAlt",text = "text",  hover = "panel",    stroke = "stroke" },
}

function Button.new(parent, opts)
	opts = opts or {}
	local v = VARIANT[opts.variant or "Primary"]

	local btn = UI.Button{
		Text = "",
		Size = opts.size or UDim2.fromOffset(120, 36),
		BackgroundColor3 = v.bg and Theme.color(v.bg) or Color3.new(1,1,1),
		BackgroundTransparency = v.bg and 0 or 1,
		AutoButtonColor = false,
		ZIndex = opts.zIndex or 1,
		Position = opts.position or UDim2.fromOffset(0, 0),
		UI.Corner(opts.radius or 8),
	}
	if v.stroke then UI.Stroke(1, Theme.color(v.stroke)).Parent = btn end

	local row = UI.Frame{
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
	}
	local list = Instance.new("UIListLayout", row)
	list.FillDirection = Enum.FillDirection.Horizontal
	list.HorizontalAlignment = Enum.HorizontalAlignment.Center
	list.VerticalAlignment = Enum.VerticalAlignment.Center
	list.Padding = UDim.new(0, 6)
	row.Parent = btn

	local icon, label
	if opts.icon then
		icon = UI.Image{
			Image = opts.icon,
			Size = UDim2.fromOffset(20, 20),
			LayoutOrder = opts.iconSide == "Right" and 2 or 1,
		}
		icon.Parent = row
	end
	if opts.text and opts.text ~= "" then
		label = UI.Text{
			Text = opts.text,
			TextColor3 = Theme.color(v.text),
			Font = Theme.font("body"),
			TextSize = opts.textSize or 16,
			TextXAlignment = Enum.TextXAlignment.Center,
			AutomaticSize = Enum.AutomaticSize.X,
			Size = UDim2.fromScale(0, 1),
			LayoutOrder = opts.iconSide == "Right" and 1 or 2,
		}
		label.Parent = row
	end

	btn.Parent = parent

	local self = setmetatable({
		_btn = btn, _label = label, _icon = icon,
		_variant = v, _disabled = false, _loading = false,
		_maid = Maid.new(),
		Clicked = Signal.new(),
	}, Class)

	self._maid:Give(btn.MouseEnter:Connect(function()
		if self._disabled or self._loading then return end
		if v.hover then
			Motion.tween(btn, { BackgroundColor3 = Theme.color(v.hover), BackgroundTransparency = v.bg and 0 or 0.2 }, Theme.ease("hover"))
		end
	end))
	self._maid:Give(btn.MouseLeave:Connect(function()
		if self._disabled or self._loading then return end
		Motion.tween(btn, {
			BackgroundColor3 = v.bg and Theme.color(v.bg) or Color3.new(1,1,1),
			BackgroundTransparency = v.bg and 0 or 1,
		}, Theme.ease("hover"))
	end))
	self._maid:Give(btn.Activated:Connect(function()
		if self._disabled or self._loading then return end
		self.Clicked:Fire()
		if opts.onClick then opts.onClick() end
	end))
	if opts.disabled then self:setDisabled(true) end
	if opts.loading then self:setLoading(true) end
	return self
end

function Class:setText(s)
	if self._label then self._label.Text = s end
end
function Class:setIcon(id)
	if self._icon then self._icon.Image = id end
end
function Class:setDisabled(d)
	self._disabled = d
	self._btn.BackgroundTransparency = d and 0.5 or (self._variant.bg and 0 or 1)
	if self._label then self._label.TextTransparency = d and 0.5 or 0 end
end
function Class:setLoading(l)
	self._loading = l
	if self._label then self._label.TextTransparency = l and 0.3 or 0 end
	-- Spinner overlay could go here; kept minimal
end
function Class:instance() return self._btn end
function Class:Destroy() self._maid:Destroy(); self._btn:Destroy() end

return Button
