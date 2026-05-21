--!nonstrict
-- Lobby/Queue: client-side mode-picker UI. Wires into Matchmaking pads or
-- a custom backend via callback.
--
-- Queue.open(playerGui, {
--   modes = {
--     { id="Solo", label="Solo", icon="...", subtitle="1v7" },
--     { id="Duo",  label="Duo",  icon="...", subtitle="2v6", requires = "Level 10" },
--   },
--   onSelect = function(modeId) ... end,
-- })

local Theme  = require(script.Parent.Parent.UI.Theme)
local UI     = require(script.Parent.Parent.UI.Core)
local Layout = require(script.Parent.Parent.UI.Layout)
local Modal  = require(script.Parent.Parent.UI.Modal)

local Queue = {}

function Queue.open(parent: Instance, cfg)
	return Modal.push{
		parent = parent,
		build = function(root)
			local panel = UI.Frame{
				Size = UDim2.fromOffset(560, 360),
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				BackgroundColor3 = Theme.color("panel"),
				UI.Corner(12),
				UI.Stroke(1, Theme.color("stroke")),
				UI.Padding(20),
			}
			panel.Parent = root
			UI.Text{
				Text = cfg.title or "Choose a Mode",
				Size = UDim2.new(1, 0, 0, 36),
				Font = Theme.font("display"), TextSize = Theme.size("titleLg"),
				TextColor3 = Theme.color("text"), TextXAlignment = Enum.TextXAlignment.Center,
			}.Parent = panel

			local row = UI.Frame{
				Size = UDim2.new(1, 0, 1, -60),
				Position = UDim2.fromOffset(0, 56),
				BackgroundTransparency = 1,
			}
			Layout.List{ direction = "Horizontal", spacing = 12, hAlign = "Center", vAlign = "Center" }.Parent = row
			row.Parent = panel
			for _, mode in ipairs(cfg.modes) do
				local card = UI.ImageButton{
					Size = UDim2.fromOffset(160, 240),
					BackgroundColor3 = Theme.color("panelAlt"),
					AutoButtonColor = false,
					UI.Corner(10),
					UI.Stroke(1, Theme.color("stroke")),
				}
				UI.Image{ Image = mode.icon or "", Size = UDim2.fromOffset(120, 120), AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 16) }.Parent = card
				UI.Text{
					Text = mode.label, Size = UDim2.new(1, 0, 0, 24),
					Position = UDim2.fromOffset(0, 150),
					TextColor3 = Theme.color("text"), Font = Theme.font("display"), TextSize = 20,
					TextXAlignment = Enum.TextXAlignment.Center,
				}.Parent = card
				UI.Text{
					Text = mode.subtitle or "", Size = UDim2.new(1, 0, 0, 16),
					Position = UDim2.fromOffset(0, 178),
					TextColor3 = Theme.color("muted"), Font = Theme.font("body"), TextSize = 13,
					TextXAlignment = Enum.TextXAlignment.Center,
				}.Parent = card
				if mode.requires then
					UI.Text{
						Text = "Requires " .. mode.requires,
						Size = UDim2.new(1, 0, 0, 14),
						Position = UDim2.fromOffset(0, 200),
						TextColor3 = Theme.color("warning"), TextSize = 11, Font = Theme.font("body"),
						TextXAlignment = Enum.TextXAlignment.Center,
					}.Parent = card
				end
				card.Parent = row
				card.Activated:Connect(function() if cfg.onSelect then cfg.onSelect(mode.id) end end)
			end
		end,
	}
end

return Queue
