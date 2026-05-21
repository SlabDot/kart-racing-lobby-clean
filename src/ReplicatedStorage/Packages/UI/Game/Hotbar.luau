--!nonstrict
-- UI/Hotbar: 10-slot bar with keybinds 1-0 and mobile-touch buttons.
--
-- local bar = Hotbar.mount(screenGui, { slots = 6, onActivate = function(idx) end })
-- bar:setSlot(1, { icon = "rbxassetid://...", label = "Pickaxe", count = 5 })
-- bar:setSelected(1)
-- bar:clearSlot(2)

local UserInputService = game:GetService("UserInputService")

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Packages = ReplicatedStorage:WaitForChild("Packages")

local Theme    = require(Packages.UI.Theme)
local UI       = require(Packages.UI.Core)
local Platform = require(Packages.Platform)
local Motion   = require(Packages.Motion)

local Hotbar = {}
local Bar = {}
Bar.__index = Bar

local KEY_FOR = {
	Enum.KeyCode.One, Enum.KeyCode.Two, Enum.KeyCode.Three,
	Enum.KeyCode.Four, Enum.KeyCode.Five, Enum.KeyCode.Six,
	Enum.KeyCode.Seven, Enum.KeyCode.Eight, Enum.KeyCode.Nine, Enum.KeyCode.Zero,
}

function Hotbar.mount(parent: Instance, opts)
	opts = opts or {}
	local slots = opts.slots or 6

	local root = UI.Frame{
		Name = "_Hotbar",
		AnchorPoint = Vector2.new(0.5, 1),
		Position = UDim2.new(0.5, 0, 1, -16),
		Size = UDim2.fromOffset(72 * slots + 8 * (slots - 1), 72),
		BackgroundTransparency = 1,
		ZIndex = 800,
	}
	local list = Instance.new("UIListLayout", root)
	list.FillDirection = Enum.FillDirection.Horizontal
	list.Padding = UDim.new(0, 8)
	list.HorizontalAlignment = Enum.HorizontalAlignment.Center
	root.Parent = parent

	local self = setmetatable({
		_root = root,
		_slots = {},
		_selected = nil,
		_onActivate = opts.onActivate or function() end,
	}, Bar)

	for i = 1, slots do
		local key = KEY_FOR[i]
		local cell = UI.ImageButton{
			Name = "Slot" .. i,
			Size = UDim2.fromOffset(72, 72),
			BackgroundColor3 = Theme.color("panel"),
			BackgroundTransparency = 0.1,
			LayoutOrder = i,
			UI.Corner(10),
			UI.Stroke(1, Theme.color("stroke")),
		}
		local icon = UI.Image{
			Name = "Icon", Size = UDim2.fromScale(0.72, 0.72),
			AnchorPoint = Vector2.new(0.5, 0.5), Position = UDim2.fromScale(0.5, 0.5),
			ImageTransparency = 1,
		}
		icon.Parent = cell
		UI.Text{
			Name = "Key", Text = Platform.isMobile() and "" or (key and key.Name:sub(-1) or tostring(i)),
			Size = UDim2.fromOffset(18, 14),
			Position = UDim2.new(1, -20, 0, 4),
			TextColor3 = Theme.color("muted"),
			TextSize = 12,
			Font = Theme.font("mono"),
		}.Parent = cell
		UI.Text{
			Name = "Count", Text = "",
			Size = UDim2.fromOffset(30, 14),
			Position = UDim2.new(1, -32, 1, -18),
			TextColor3 = Theme.color("text"),
			TextSize = 13,
			TextXAlignment = Enum.TextXAlignment.Right,
			Font = Theme.font("body"),
		}.Parent = cell
		cell.Parent = root
		cell.Activated:Connect(function() self._onActivate(i) end)
		self._slots[i] = { cell = cell, icon = icon, payload = nil }
	end

	UserInputService.InputBegan:Connect(function(input, processed)
		if processed then return end
		for i, key in ipairs(KEY_FOR) do
			if input.KeyCode == key and self._slots[i] then
				self._onActivate(i)
				break
			end
		end
	end)

	return self
end

function Bar:setSlot(idx, payload)
	local s = self._slots[idx]; if not s then return end
	s.payload = payload
	s.icon.Image = payload.icon or ""
	s.icon.ImageTransparency = payload.icon and 0 or 1
	s.cell:FindFirstChild("Count").Text = payload.count and tostring(payload.count) or ""
end
function Bar:clearSlot(idx)
	local s = self._slots[idx]; if not s then return end
	s.payload = nil
	s.icon.Image = ""; s.icon.ImageTransparency = 1
	s.cell:FindFirstChild("Count").Text = ""
end
function Bar:setSelected(idx)
	for i, s in ipairs(self._slots) do
		local stroke = s.cell:FindFirstChildOfClass("UIStroke")
		if stroke then
			stroke.Color = i == idx and Theme.color("accent") or Theme.color("stroke")
			stroke.Thickness = i == idx and 2 or 1
		end
	end
	self._selected = idx
end
function Bar:Destroy() self._root:Destroy() end

return Hotbar
