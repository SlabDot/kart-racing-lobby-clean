--!nonstrict
-- Menus/DailyReward: N-day streak grid + claim button + countdown.
--
-- DailyReward.open(playerGui, {
--   day = 3,            -- current streak day (1..N)
--   claimable = true,
--   nextClaimSecs = 4200,
--   rewards = {
--     { day=1, label="$100",  icon="..." },
--     { day=2, label="$250",  icon="..." },
--     { day=3, label="Crate", icon="..." },
--     ...
--   },
--   onClaim = function() ... end,
-- })

local Theme  = require(script.Parent.Parent.UI.Theme)
local UI     = require(script.Parent.Parent.UI.Core)
local Layout = require(script.Parent.Parent.UI.Layout)
local Modal  = require(script.Parent.Parent.UI.Modal)
local Format = require(script.Parent.Parent.Format)

local DailyReward = {}

function DailyReward.open(parent: Instance, cfg)
	return Modal.push{
		parent = parent,
		build = function(root)
			local panel = UI.Frame{
				Size = UDim2.fromOffset(560, 480),
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				BackgroundColor3 = Theme.color("panel"),
				UI.Corner(12),
				UI.Stroke(1, Theme.color("stroke")),
				UI.Padding(20),
			}
			panel.Parent = root
			UI.Text{
				Text = "Daily Rewards",
				Size = UDim2.new(1, 0, 0, 36),
				Font = Theme.font("display"), TextSize = Theme.size("titleLg"),
				TextColor3 = Theme.color("text"), TextXAlignment = Enum.TextXAlignment.Center,
			}.Parent = panel

			local grid = UI.Frame{
				Size = UDim2.new(1, 0, 0, 300),
				Position = UDim2.fromOffset(0, 50),
				BackgroundTransparency = 1,
			}
			Layout.Grid{ cellSize = UDim2.fromOffset(90, 110), padding = UDim2.fromOffset(8, 8) }.Parent = grid
			grid.Parent = panel
			for _, r in ipairs(cfg.rewards) do
				local claimed = r.day < cfg.day
				local current = r.day == cfg.day
				local cell = UI.Frame{
					BackgroundColor3 = current and Theme.color("accentDk") or Theme.color("panelAlt"),
					UI.Corner(8),
					UI.Stroke(current and 2 or 1, current and Theme.color("accent") or Theme.color("stroke")),
				}
				UI.Text{
					Text = "Day " .. r.day, Size = UDim2.new(1, 0, 0, 20),
					Position = UDim2.fromOffset(0, 4),
					TextColor3 = Theme.color("muted"), TextSize = 12, Font = Theme.font("body"),
					TextXAlignment = Enum.TextXAlignment.Center,
				}.Parent = cell
				if r.icon then
					UI.Image{ Image = r.icon, Size = UDim2.fromOffset(60, 60), AnchorPoint = Vector2.new(0.5, 0), Position = UDim2.new(0.5, 0, 0, 24) }.Parent = cell
				end
				UI.Text{
					Text = r.label, Size = UDim2.new(1, 0, 0, 16),
					Position = UDim2.new(0, 0, 1, -20),
					TextColor3 = Theme.color("text"), TextSize = 12, Font = Theme.font("body"),
					TextXAlignment = Enum.TextXAlignment.Center,
				}.Parent = cell
				if claimed then
					UI.Image{
						Image = "rbxasset://textures/ui/Controls/checkmark.png",
						Size = UDim2.fromOffset(24, 24),
						AnchorPoint = Vector2.new(1, 0), Position = UDim2.new(1, -4, 0, 4),
						ImageColor3 = Theme.color("success"),
					}.Parent = cell
				end
				cell.Parent = grid
			end

			local claimBtn = UI.Button{
				Text = cfg.claimable and "CLAIM" or ("Next in " .. Format.Duration(cfg.nextClaimSecs or 0)),
				Size = UDim2.new(0.6, 0, 0, 44),
				AnchorPoint = Vector2.new(0.5, 1),
				Position = UDim2.new(0.5, 0, 1, -10),
				BackgroundColor3 = cfg.claimable and Theme.color("success") or Theme.color("muted"),
				Font = Theme.font("display"), TextSize = 20,
				UI.Corner(8),
			}
			claimBtn.AutoButtonColor = cfg.claimable
			claimBtn.Parent = panel
			if cfg.claimable then
				claimBtn.Activated:Connect(function() if cfg.onClaim then cfg.onClaim() end end)
			end
		end,
	}
end

return DailyReward
