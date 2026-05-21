--!nonstrict
-- Menus/Inventory: grid + categories + sort + count badge.
--
-- Inventory.open(playerGui, {
--   title = "Inventory",
--   categories = { "All", "Tools", "Materials", "Cosmetic" },
--   items = { { id="Pickaxe", name="Pickaxe", icon="...", category="Tools", count=1 }, ... },
--   onUse  = function(itemId) ... end,
--   onDrop = function(itemId) ... end,
-- })

local Theme  = require(script.Parent.Parent.UI.Theme)
local UI     = require(script.Parent.Parent.UI.Core)
local Layout = require(script.Parent.Parent.UI.Layout)
local Modal  = require(script.Parent.Parent.UI.Modal)

local Inventory = {}

function Inventory.open(parent: Instance, cfg)
	local cat = cfg.categories and cfg.categories[1] or "All"
	return Modal.push{
		parent = parent,
		build = function(root)
			local panel = UI.Frame{
				Size = UDim2.fromOffset(680, 520),
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				BackgroundColor3 = Theme.color("panel"),
				UI.Corner(12),
				UI.Stroke(1, Theme.color("stroke")),
				UI.Padding(16),
			}
			panel.Parent = root
			UI.Text{
				Text = cfg.title or "Inventory",
				Size = UDim2.new(1, 0, 0, 32),
				Font = Theme.font("display"), TextSize = Theme.size("title"),
				TextColor3 = Theme.color("text"), TextXAlignment = Enum.TextXAlignment.Center,
			}.Parent = panel

			local catRow = UI.Frame{
				Size = UDim2.new(1, 0, 0, 30),
				Position = UDim2.fromOffset(0, 40),
				BackgroundTransparency = 1,
			}
			Layout.List{ direction = "Horizontal", spacing = 4, hAlign = "Center" }.Parent = catRow
			catRow.Parent = panel
			for _, c in ipairs(cfg.categories or { "All" }) do
				local b = UI.Button{
					Text = c, Size = UDim2.fromOffset(100, 28),
					BackgroundColor3 = c == cat and Theme.color("accent") or Theme.color("panelAlt"),
					UI.Corner(6),
				}
				b.Parent = catRow
				b.Activated:Connect(function() cat = c; Inventory.open(parent, cfg) end)
			end

			local grid = UI.Scroll{
				Size = UDim2.new(1, 0, 1, -90),
				Position = UDim2.fromOffset(0, 82),
				BackgroundTransparency = 1,
				CanvasSize = UDim2.fromScale(0, 0),
				AutomaticCanvasSize = Enum.AutomaticSize.Y,
				ScrollBarThickness = 4,
			}
			Layout.Grid{ cellSize = UDim2.fromOffset(96, 96), padding = UDim2.fromOffset(6, 6) }.Parent = grid
			grid.Parent = panel
			for _, item in ipairs(cfg.items or {}) do
				if cat == "All" or item.category == cat then
					local cell = UI.ImageButton{
						Image = item.icon or "",
						BackgroundColor3 = Theme.color("panelAlt"),
						UI.Corner(8),
						UI.Stroke(1, Theme.color("stroke")),
					}
					UI.Text{
						Text = tostring(item.count or 1),
						Size = UDim2.fromOffset(30, 16),
						AnchorPoint = Vector2.new(1, 1),
						Position = UDim2.new(1, -4, 1, -4),
						TextColor3 = Theme.color("text"), TextSize = 12,
						Font = Theme.font("mono"),
						TextXAlignment = Enum.TextXAlignment.Right,
					}.Parent = cell
					cell.Parent = grid
					cell.Activated:Connect(function() if cfg.onUse then cfg.onUse(item.id) end end)
				end
			end
		end,
	}
end

return Inventory
