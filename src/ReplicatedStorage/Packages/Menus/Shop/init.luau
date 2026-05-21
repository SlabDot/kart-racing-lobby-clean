--!nonstrict
-- Menus/Shop: generic shop grid. Data-driven; no game knowledge.
--
-- Shop.open(playerGui, {
--   title = "Drill Shop",
--   tabs  = { { id = "Drills", label = "Drills" }, { id = "Boosts", label = "Boosts" } },
--   items = {
--     { id = "Bronze",  tab = "Drills", name = "Bronze Drill", icon = "rbxassetid://...",
--       price = 100, currency = "Cash", owned = false, equipped = false },
--     ...
--   },
--   onBuy   = function(itemId) ... end,
--   onEquip = function(itemId) ... end,
-- })

local Theme  = require(script.Parent.Parent.UI.Theme)
local UI     = require(script.Parent.Parent.UI.Core)
local Layout = require(script.Parent.Parent.UI.Layout)
local Modal  = require(script.Parent.Parent.UI.Modal)
local Format = require(script.Parent.Parent.Format)

local Shop = {}

local function buildCard(item, cfg)
	local card = UI.Frame{
		Size = UDim2.fromOffset(160, 200),
		BackgroundColor3 = Theme.color("panelAlt"),
		UI.Corner(10),
		UI.Stroke(1, Theme.color("stroke")),
		UI.Padding(8),
	}
	UI.Image{
		Image = item.icon or "",
		Size = UDim2.new(1, 0, 0, 100),
		BackgroundTransparency = 1,
	}.Parent = card
	UI.Text{
		Text = item.name, Size = UDim2.new(1, 0, 0, 22),
		Position = UDim2.fromOffset(0, 108),
		TextColor3 = Theme.color("text"),
		Font = Theme.font("body"), TextSize = 14,
		TextXAlignment = Enum.TextXAlignment.Center,
	}.Parent = card

	local btn = UI.Button{
		Size = UDim2.new(1, 0, 0, 32),
		Position = UDim2.new(0, 0, 1, -32),
		UI.Corner(6),
	}
	if item.equipped then
		btn.Text = "EQUIPPED"; btn.BackgroundColor3 = Theme.color("muted")
		btn.AutoButtonColor = false
	elseif item.owned then
		btn.Text = "EQUIP"; btn.BackgroundColor3 = Theme.color("accent")
		btn.Activated:Connect(function() if cfg.onEquip then cfg.onEquip(item.id) end end)
	else
		btn.Text = "$" .. Format.Number(item.price or 0)
		btn.BackgroundColor3 = Theme.color("success")
		btn.Activated:Connect(function() if cfg.onBuy then cfg.onBuy(item.id) end end)
	end
	btn.Parent = card
	return card
end

function Shop.open(parent: Instance, cfg)
	local currentTab = cfg.tabs and cfg.tabs[1] and cfg.tabs[1].id or nil

	return Modal.push{
		parent = parent,
		build = function(root)
			local panel = UI.Frame{
				Size = UDim2.fromOffset(720, 540),
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				BackgroundColor3 = Theme.color("panel"),
				UI.Corner(12),
				UI.Stroke(1, Theme.color("stroke")),
				UI.Padding(16),
			}
			panel.Parent = root
			UI.Text{
				Text = cfg.title or "Shop",
				Size = UDim2.new(1, 0, 0, 32),
				Font = Theme.font("display"), TextSize = Theme.size("title"),
				TextColor3 = Theme.color("text"),
				TextXAlignment = Enum.TextXAlignment.Center,
			}.Parent = panel

			-- Tabs row
			local tabsRow
			if cfg.tabs then
				tabsRow = UI.Frame{
					Size = UDim2.new(1, 0, 0, 32),
					Position = UDim2.fromOffset(0, 42),
					BackgroundTransparency = 1,
				}
				Layout.List{ direction = "Horizontal", spacing = 6, hAlign = "Center" }.Parent = tabsRow
				tabsRow.Parent = panel
				for _, tab in ipairs(cfg.tabs) do
					local tb = UI.Button{
						Text = tab.label, Size = UDim2.fromOffset(120, 32),
						BackgroundColor3 = tab.id == currentTab and Theme.color("accent") or Theme.color("panelAlt"),
						UI.Corner(6),
					}
					tb.Parent = tabsRow
					tb.Activated:Connect(function() currentTab = tab.id; Shop.open(parent, cfg) end) -- naive rebuild
				end
			end

			local grid = UI.Scroll{
				Size = UDim2.new(1, 0, 1, -100),
				Position = UDim2.fromOffset(0, 92),
				BackgroundTransparency = 1,
				CanvasSize = UDim2.fromScale(0, 0),
				AutomaticCanvasSize = Enum.AutomaticSize.Y,
				ScrollBarThickness = 4,
			}
			Layout.Grid{ cellSize = UDim2.fromOffset(160, 200), padding = UDim2.fromOffset(8, 8) }.Parent = grid
			grid.Parent = panel
			for _, item in ipairs(cfg.items or {}) do
				if not currentTab or item.tab == currentTab then
					buildCard(item, cfg).Parent = grid
				end
			end
		end,
	}
end

return Shop
