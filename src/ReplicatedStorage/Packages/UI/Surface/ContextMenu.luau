--!nonstrict
-- UI/ContextMenu: right-click / long-press popup menu anchored at a point.
--
-- ContextMenu.open(playerGui, Vector2.new(mouseX, mouseY), {
--   items = {
--     { id = "rename", label = "Rename", icon = "...", onSelect = function() end },
--     { id = "delete", label = "Delete", danger = true, onSelect = function() end },
--     { divider = true },
--     { id = "props", label = "Properties", onSelect = function() end, disabled = true },
--   },
--   onClose = function() end,
-- })
-- Closes on: item click, outside click, ESC.

local UserInputService = game:GetService("UserInputService")

local RS = game:GetService("ReplicatedStorage")
local Packages = RS:WaitForChild("Packages")
local Theme  = require(Packages.UI.Theme)
local UI     = require(Packages.UI.Core)
local Motion = require(Packages.Motion)

local ContextMenu = {}

local _open = nil  -- only one context menu at a time

function ContextMenu.open(parent: Instance, point: Vector2, cfg)
	if _open then _open:close() end
	cfg = cfg or {}

	local width = cfg.width or 200
	local itemH = 30
	local count = 0
	for _, it in ipairs(cfg.items or {}) do
		count += it.divider and 1 or 1
	end
	local height = (itemH * count) + 8

	local menu = UI.Frame{
		Name = "_ContextMenu",
		Size = UDim2.fromOffset(width, height),
		Position = UDim2.fromOffset(point.X, point.Y),
		BackgroundColor3 = Theme.color("panel"),
		ZIndex = Theme.zindex("contextMenu"),
		UI.Corner(8),
		UI.Stroke(1, Theme.color("stroke")),
		UI.Padding(4),
	}
	local list = Instance.new("UIListLayout", menu)
	list.Padding = UDim.new(0, 0)

	for _, it in ipairs(cfg.items or {}) do
		if it.divider then
			local d = UI.Frame{
				Size = UDim2.new(1, -8, 0, 1),
				BackgroundColor3 = Theme.color("stroke"),
			}
			d.Parent = menu
		else
			local btn = UI.Button{
				Text = "",
				Size = UDim2.new(1, 0, 0, itemH),
				BackgroundColor3 = Theme.color("panel"),
				BackgroundTransparency = 1,
				AutoButtonColor = false,
				UI.Corner(4),
				UI.Padding({ left = 10, right = 10 }),
			}
			local label = UI.Text{
				Text = it.label or "",
				Size = UDim2.new(1, -20, 1, 0),
				TextColor3 = it.danger and Theme.color("danger") or Theme.color("text"),
				TextTransparency = it.disabled and 0.5 or 0,
				Font = Theme.font("body"), TextSize = 14,
				TextXAlignment = Enum.TextXAlignment.Left,
			}
			label.Parent = btn
			btn.Parent = menu
			if not it.disabled then
				btn.MouseEnter:Connect(function() btn.BackgroundTransparency = 0; btn.BackgroundColor3 = Theme.color("panelAlt") end)
				btn.MouseLeave:Connect(function() btn.BackgroundTransparency = 1 end)
				btn.Activated:Connect(function()
					if it.onSelect then it.onSelect() end
					ContextMenu.close()
				end)
			end
		end
	end

	-- Click-catcher behind to close on outside click
	local backdrop = UI.Button{
		Text = "",
		Size = UDim2.fromScale(1, 1),
		BackgroundTransparency = 1,
		AutoButtonColor = false,
		ZIndex = Theme.zindex("contextMenu") - 1,
	}
	backdrop.Parent = parent
	backdrop.Activated:Connect(function() ContextMenu.close() end)

	menu.Parent = parent
	-- Quick pop-in
	local scale = Instance.new("UIScale", menu); scale.Scale = 0.9
	Motion.tween(scale, { Scale = 1 }, Theme.ease("hover"))

	local entry = { _menu = menu, _backdrop = backdrop, _onClose = cfg.onClose, _closed = false }
	function entry:close()
		if self._closed then return end
		self._closed = true
		_open = nil
		self._menu:Destroy()
		self._backdrop:Destroy()
		if self._onClose then task.spawn(self._onClose) end
	end
	_open = entry
	return entry
end

function ContextMenu.close() if _open then _open:close() end end

-- ESC closes
UserInputService.InputBegan:Connect(function(input, processed)
	if processed then return end
	if input.KeyCode == Enum.KeyCode.Escape and _open then ContextMenu.close() end
end)

return ContextMenu
