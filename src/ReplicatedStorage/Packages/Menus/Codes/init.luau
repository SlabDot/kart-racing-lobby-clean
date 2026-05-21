--!nonstrict
-- Menus/Codes: code redemption input box.
--
-- Codes.open(playerGui, {
--   onRedeem = function(code) return { ok = true, message = "+100 Cash" } end,
-- })

local Theme = require(script.Parent.Parent.UI.Theme)
local UI    = require(script.Parent.Parent.UI.Core)
local Modal = require(script.Parent.Parent.UI.Modal)

local Codes = {}

function Codes.open(parent: Instance, cfg)
	return Modal.push{
		parent = parent,
		build = function(root)
			local panel = UI.Frame{
				Size = UDim2.fromOffset(420, 220),
				AnchorPoint = Vector2.new(0.5, 0.5),
				Position = UDim2.fromScale(0.5, 0.5),
				BackgroundColor3 = Theme.color("panel"),
				UI.Corner(12),
				UI.Stroke(1, Theme.color("stroke")),
				UI.Padding(16),
			}
			panel.Parent = root
			UI.Text{
				Text = "Redeem Code", Size = UDim2.new(1, 0, 0, 28),
				Font = Theme.font("display"), TextSize = Theme.size("title"),
				TextColor3 = Theme.color("text"), TextXAlignment = Enum.TextXAlignment.Center,
			}.Parent = panel
			local input = Instance.new("TextBox")
			input.Size = UDim2.new(1, 0, 0, 36)
			input.Position = UDim2.fromOffset(0, 48)
			input.BackgroundColor3 = Theme.color("panelAlt")
			input.BorderSizePixel = 0
			input.PlaceholderText = "Enter code..."
			input.PlaceholderColor3 = Theme.color("muted")
			input.TextColor3 = Theme.color("text")
			input.Font = Enum.Font.GothamMedium
			input.TextSize = 16
			input.ClearTextOnFocus = false
			local cor = Instance.new("UICorner", input); cor.CornerRadius = UDim.new(0, 6)
			input.Parent = panel

			local feedback = UI.Text{
				Text = "", Size = UDim2.new(1, 0, 0, 24),
				Position = UDim2.fromOffset(0, 96),
				TextColor3 = Theme.color("muted"), TextSize = 14,
				Font = Theme.font("body"), TextXAlignment = Enum.TextXAlignment.Center,
			}; feedback.Parent = panel

			local btn = UI.Button{
				Text = "REDEEM", Size = UDim2.new(1, 0, 0, 40),
				Position = UDim2.new(0, 0, 1, -40),
				BackgroundColor3 = Theme.color("success"),
				Font = Theme.font("display"), TextSize = 18,
				UI.Corner(8),
			}; btn.Parent = panel
			btn.Activated:Connect(function()
				if not cfg.onRedeem then return end
				local result = cfg.onRedeem(input.Text)
				feedback.Text = result.message or (result.ok and "Redeemed!" or "Invalid")
				feedback.TextColor3 = result.ok and Theme.color("success") or Theme.color("danger")
				if result.ok then input.Text = "" end
			end)
		end,
	}
end

return Codes
