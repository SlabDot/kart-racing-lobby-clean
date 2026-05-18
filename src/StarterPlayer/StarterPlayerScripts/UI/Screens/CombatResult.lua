--[[
	CombatResult — small bottom-left banner that flashes after each combat,
	TFT-style: big VICTORY / DEFEAT word + HP delta beneath.

	Driven by CombatResultFX from the server (fires once per combat end).
	Auto-hides after ~3s, also fades out cleanly if a new combat starts
	while the previous result is still on screen.

	Public:
	  :Show({ won = bool, damage = number, nextLabel? = string })
	  :Hide()
--]]

local TweenService = game:GetService("TweenService")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local CombatResult = Component.extend("CombatResult")
Component.bindNew(CombatResult)
CombatResult.SkipResponsiveScale = true  -- full-screen modal: avoid double-shrinking

CombatResult.Transitions = { enter = "FadeScale", exit = "Fade" }

local VICTORY_COLOR = Color3.fromRGB(120, 220, 140)
local DEFEAT_COLOR  = Color3.fromRGB(255, 110, 110)
local SHOW_SECONDS  = 5.5     -- lives most of PostCombatSeconds (7s)

-- Tint the "Next: …" line by the upcoming round's kind so the player can
-- read it at a glance ("oh, carousel coming up").
local KIND_COLOR = {
	pvp      = Color3.fromRGB(255, 110, 110),
	pve      = Color3.fromRGB(120, 220, 140),
	carousel = Color3.fromRGB(180, 140, 255),
	augment  = Color3.fromRGB(255, 196, 64),
	spacegod = Color3.fromRGB(120, 200, 255),
}

local IN_TWEEN  = TweenInfo.new(0.28, Enum.EasingStyle.Quart, Enum.EasingDirection.Out)
local OUT_TWEEN = TweenInfo.new(0.22, Enum.EasingStyle.Quart, Enum.EasingDirection.In)

function CombatResult:Render()
	local refs = self.refs

	local panel = e("Frame", {
		Name = "Panel",
		AnchorPoint = Vector2.new(0, 1),
		-- Off-screen left starting position; tween in on Show().
		Position = UDim2.new(0, -320, 1, -140),
		Size = UDim2.fromOffset(300, 100),
		BackgroundColor3 = Color3.fromRGB(12, 14, 22),
		BackgroundTransparency = 0.05,
		BorderSizePixel = 0,
		Visible = false,
		Ref = function(i) refs.panel = i end,
		Children = {
			e("UICorner", { CornerRadius = UDim.new(0, 8) }),
			e("UIStroke", {
				Color = VICTORY_COLOR,
				Thickness = 2,
				Transparency = 0.2,
				Ref = function(i) refs.stroke = i end,
			}),

			-- Accent stripe on the left edge — colored by result.
			e("Frame", {
				Name = "Stripe",
				Size = UDim2.new(0, 6, 1, 0),
				BackgroundColor3 = VICTORY_COLOR,
				BorderSizePixel = 0,
				Ref = function(i) refs.stripe = i end,
				Children = {
					-- Round only the right side of the stripe so the panel
					-- corner radius stays consistent visually.
					e("UICorner", { CornerRadius = UDim.new(0, 8) }),
				},
			}),

			Primitives.Label({
				Name = "Headline",
				Text = "VICTORY",
				Font = Theme.Font,
				TextSize = 36,
				TextColor3 = VICTORY_COLOR,
				TextXAlignment = Enum.TextXAlignment.Left,
				Position = UDim2.new(0, 22, 0, 12),
				Size = UDim2.new(1, -32, 0, 38),
				BackgroundTransparency = 1,
				Ref = function(i) refs.headline = i end,
			}),

			Primitives.Label({
				Name = "Damage",
				Text = "-0 HP",
				Font = Theme.FontRegular,
				TextSize = 18,
				TextColor3 = Theme.Colors.Text,
				TextXAlignment = Enum.TextXAlignment.Left,
				Position = UDim2.new(0, 22, 0, 52),
				Size = UDim2.new(1, -32, 0, 22),
				BackgroundTransparency = 1,
				Ref = function(i) refs.damage = i end,
			}),

			Primitives.Label({
				Name = "Next",
				Text = "",
				Font = Theme.FontRegular,
				TextSize = 14,
				TextColor3 = Theme.Colors.TextMuted,
				TextXAlignment = Enum.TextXAlignment.Left,
				Position = UDim2.new(0, 22, 0, 76),
				Size = UDim2.new(1, -32, 0, 18),
				BackgroundTransparency = 1,
				Ref = function(i) refs.nextLabel = i end,
			}),
		},
	})

	return e("ScreenGui", {
		Name = "CombatResultOverlay",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 85,
		Ref = function(i) refs.root = i end,
		Children = { panel },
	})
end

function CombatResult:Show(payload)
	payload = payload or {}
	local refs = self.refs
	if not refs.panel then return end

	local won   = payload.won and true or false
	local color = won and VICTORY_COLOR or DEFEAT_COLOR
	local damage = math.floor(payload.damage or 0)

	refs.headline.Text       = won and "VICTORY" or "DEFEAT"
	refs.headline.TextColor3 = color
	refs.stripe.BackgroundColor3 = color
	refs.stroke.Color        = color

	if won then
		refs.damage.Text = "+0 HP"
	else
		refs.damage.Text = string.format("-%d HP", damage)
	end

	-- "Next: Stage X-Y · Label" preview, tinted by upcoming round kind.
	local parts = {}
	if payload.nextStage and payload.nextRound then
		table.insert(parts, string.format("Round %d-%d", payload.nextStage, payload.nextRound))
	end
	if payload.nextLabel and payload.nextLabel ~= "" then
		table.insert(parts, payload.nextLabel)
	end
	if #parts > 0 then
		refs.nextLabel.Text = "Next: " .. table.concat(parts, " · ")
		refs.nextLabel.TextColor3 = KIND_COLOR[payload.nextKind] or Theme.Colors.TextMuted
	else
		refs.nextLabel.Text = ""
	end

	refs.panel.Visible = true
	-- Cancel any in-flight slide-out and reset to off-screen for re-entry.
	refs.panel.Position = UDim2.new(0, -320, 1, -140)
	TweenService:Create(refs.panel, IN_TWEEN, {
		Position = UDim2.new(0, 20, 1, -140),
	}):Play()

	-- Schedule the auto-hide. The token guards against an overlapping Show()
	-- racing this thread to hide a fresh banner.
	self._showToken = (self._showToken or 0) + 1
	local token = self._showToken
	task.delay(SHOW_SECONDS, function()
		if self._showToken == token then self:Hide() end
	end)
end

function CombatResult:Hide()
	local refs = self.refs
	if not refs.panel or not refs.panel.Visible then return end
	local tween = TweenService:Create(refs.panel, OUT_TWEEN, {
		Position = UDim2.new(0, -320, 1, -140),
	})
	tween:Play()
	tween.Completed:Connect(function()
		-- Only hide if we haven't been re-shown during the slide-out.
		if refs.panel and refs.panel.Position.X.Offset <= -300 then
			refs.panel.Visible = false
		end
	end)
end

return CombatResult
