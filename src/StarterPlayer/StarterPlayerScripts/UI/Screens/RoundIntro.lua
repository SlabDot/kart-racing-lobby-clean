--[[
	RoundIntro — TFT-style splash card shown at the start of each planning
	phase. Reads from the RoundIntro remote (fired once per round transition
	by RoundManager.setPhase) and pops a brief banner with the stage/round
	number and the round's label/kind (PvP / Carousel / Wolves / etc.).

	Lives above gameplay UI but below MatchEnd. Auto-hides after ~2.2s.
]]

local TweenService = game:GetService("TweenService")

local Framework  = script.Parent.Parent:WaitForChild("Framework")
local e          = require(Framework:WaitForChild("Create"))
local Component  = require(Framework:WaitForChild("Component"))
local Primitives = require(Framework:WaitForChild("Primitives"))
local Theme      = require(Framework:WaitForChild("Theme"))

local RoundIntro = Component.extend("RoundIntro")
Component.bindNew(RoundIntro)

local KIND_COLOR = {
	pvp      = Color3.fromRGB(255, 110, 110),
	pve      = Color3.fromRGB(120, 220, 140),
	carousel = Color3.fromRGB(180, 140, 255),
}

function RoundIntro:Render()
	local refs = self.refs

	local card = e("Frame", {
		Name = "Card",
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(0.5, 0, 0.32, 0),
		Size = UDim2.fromOffset(560, 130),
		BackgroundColor3 = Color3.fromRGB(18, 22, 32),
		BackgroundTransparency = 0.1,
		BorderSizePixel = 0,
		Visible = false,
		Ref = function(i) refs.card = i end,
		Children = {
			e("UICorner", { CornerRadius = UDim.new(0, 10) }),
			e("UIStroke", {
				Color = Color3.fromRGB(255, 220, 110),
				Thickness = 2,
				Transparency = 0.3,
				Ref = function(i) refs.stroke = i end,
			}),
			Primitives.Label({
				Name = "Stage",
				Text = "",
				Font = Theme.FontRegular,
				TextSize = 16,
				TextColor3 = Theme.Colors.TextMuted,
				TextXAlignment = Enum.TextXAlignment.Center,
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.new(0.5, 0, 0, 12),
				Size = UDim2.new(1, -20, 0, 20),
				Ref = function(i) refs.stage = i end,
			}),
			Primitives.Label({
				Name = "RoundLabel",
				Text = "",
				Font = Theme.Font,
				TextSize = 42,
				TextColor3 = Theme.Colors.Accent,
				TextStrokeTransparency = 0.4,
				TextXAlignment = Enum.TextXAlignment.Center,
				AnchorPoint = Vector2.new(0.5, 0),
				Position = UDim2.new(0.5, 0, 0, 36),
				Size = UDim2.new(1, -20, 0, 56),
				Ref = function(i) refs.label = i end,
			}),
			Primitives.Label({
				Name = "Kind",
				Text = "",
				Font = Theme.FontRegular,
				TextSize = 14,
				TextColor3 = Theme.Colors.TextMuted,
				TextXAlignment = Enum.TextXAlignment.Center,
				AnchorPoint = Vector2.new(0.5, 1),
				Position = UDim2.new(0.5, 0, 1, -10),
				Size = UDim2.new(1, -20, 0, 18),
				Ref = function(i) refs.kind = i end,
			}),
		},
	})

	return e("ScreenGui", {
		Name = "RoundIntroOverlay",
		ResetOnSpawn = false,
		IgnoreGuiInset = true,
		DisplayOrder = 90,
		Enabled = false,
		Ref = function(i) refs.root = i end,
		Children = { card },
	})
end

function RoundIntro:Show(payload)
	if not payload then return end
	local refs = self.refs
	local card, stage, label, kind, stroke =
		refs.card, refs.stage, refs.label, refs.kind, refs.stroke
	if not card then return end

	stage.Text = string.format("STAGE %d  •  ROUND %d", payload.stage or 1, payload.round or 1)
	label.Text = string.upper(payload.label or "—")
	kind.Text  = payload.stageName or ""

	local accent = KIND_COLOR[payload.kind] or Color3.fromRGB(255, 220, 110)
	label.TextColor3 = accent
	if stroke then stroke.Color = accent end

	-- Cancel any pending hide so back-to-back fires don't flicker.
	if self._hideToken then self._hideToken = nil end
	local token = {}
	self._hideToken = token

	refs.root.Enabled = true
	card.Visible = true
	card.Size = UDim2.fromOffset(480, 110)
	card.BackgroundTransparency = 1
	for _, child in ipairs(card:GetChildren()) do
		if child:IsA("TextLabel") then child.TextTransparency = 1 end
	end

	local tweenIn = TweenInfo.new(0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	TweenService:Create(card, tweenIn, {
		Size = UDim2.fromOffset(560, 130),
		BackgroundTransparency = 0.1,
	}):Play()
	for _, child in ipairs(card:GetChildren()) do
		if child:IsA("TextLabel") then
			TweenService:Create(child, tweenIn, { TextTransparency = 0 }):Play()
		end
	end

	task.delay(2.8, function()
		if self._hideToken ~= token then return end
		local tweenOut = TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		TweenService:Create(card, tweenOut, { BackgroundTransparency = 1 }):Play()
		for _, child in ipairs(card:GetChildren()) do
			if child:IsA("TextLabel") then
				TweenService:Create(child, tweenOut, { TextTransparency = 1 }):Play()
			end
		end
		task.wait(0.32)
		if self._hideToken == token then
			card.Visible = false
			refs.root.Enabled = false
		end
	end)
end

return RoundIntro
