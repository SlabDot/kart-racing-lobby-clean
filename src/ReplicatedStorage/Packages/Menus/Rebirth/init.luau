--!nonstrict
-- Menus/Rebirth: confirm-to-rebirth dialog with stat previews + progress bar.
--
-- Rebirth.open(playerGui, {
--   currentRebirths = 3,
--   nextMultiplier = "+0.25/sec",
--   progress = 0.85,                  -- 0..1 toward next eligible rebirth
--   canRebirth = true,
--   requirementText = "Reach $10M to rebirth",
--   onConfirm = function() ... end,
-- })

local Theme = require(script.Parent.Parent.UI.Theme)
local UI    = require(script.Parent.Parent.UI.Core)
local Modal = require(script.Parent.Parent.UI.Modal)

local Rebirth = {}

function Rebirth.open(parent: Instance, cfg)
	return Modal.push{
		parent = parent,
		build = function(root)
			local panel = UI.Frame{
				Size = UDim2.fromOffset(440, 360),
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				BackgroundColor3 = Theme.color("panel"),
				UI.Corner(12),
				UI.Stroke(1, Theme.color("stroke")),
				UI.Padding(18),
			}
			panel.Parent = root
			UI.Text{
				Text = "Rebirth", Size = UDim2.new(1, 0, 0, 36),
				Font = Theme.font("display"), TextSize = Theme.size("titleLg"),
				TextColor3 = Theme.color("text"), TextXAlignment = Enum.TextXAlignment.Center,
			}.Parent = panel

			UI.Text{
				Text = ("Current rebirths: %d"):format(cfg.currentRebirths or 0),
				Size = UDim2.new(1, 0, 0, 22),
				Position = UDim2.fromOffset(0, 50),
				TextColor3 = Theme.color("muted"), TextSize = 14,
				Font = Theme.font("body"), TextXAlignment = Enum.TextXAlignment.Center,
			}.Parent = panel
			UI.Text{
				Text = "Next: " .. (cfg.nextMultiplier or ""),
				Size = UDim2.new(1, 0, 0, 22),
				Position = UDim2.fromOffset(0, 76),
				TextColor3 = Theme.color("accent"), TextSize = 16,
				Font = Theme.font("body"), TextXAlignment = Enum.TextXAlignment.Center,
			}.Parent = panel

			-- Progress bar
			local barBg = UI.Frame{
				Size = UDim2.new(1, 0, 0, 18),
				Position = UDim2.fromOffset(0, 130),
				BackgroundColor3 = Theme.color("panelAlt"),
				UI.Corner(9),
			}
			local fill = UI.Frame{
				Size = UDim2.fromScale(math.clamp(cfg.progress or 0, 0, 1), 1),
				BackgroundColor3 = Theme.color("success"),
				UI.Corner(9),
			}
			fill.Parent = barBg
			barBg.Parent = panel

			UI.Text{
				Text = cfg.requirementText or "",
				Size = UDim2.new(1, 0, 0, 40),
				Position = UDim2.fromOffset(0, 170),
				TextColor3 = Theme.color("muted"), TextSize = 13,
				TextWrapped = true,
				Font = Theme.font("body"), TextXAlignment = Enum.TextXAlignment.Center,
			}.Parent = panel

			local btn = UI.Button{
				Text = cfg.canRebirth and "REBIRTH" or "LOCKED",
				Size = UDim2.new(1, 0, 0, 48),
				Position = UDim2.new(0, 0, 1, -48),
				BackgroundColor3 = cfg.canRebirth and Theme.color("danger") or Theme.color("muted"),
				Font = Theme.font("display"), TextSize = 22,
				UI.Corner(8),
			}
			btn.AutoButtonColor = cfg.canRebirth or false
			btn.Parent = panel
			if cfg.canRebirth then
				btn.Activated:Connect(function() if cfg.onConfirm then cfg.onConfirm() end end)
			end
		end,
	}
end

return Rebirth
