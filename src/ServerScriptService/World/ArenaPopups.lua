--[[
	ArenaPopups — short-lived floating tweens above a podium's avatar.

	ShowDamage(podium, amount) — red "-N HP" rises + fades.
	ShowWin(podium)             — green "WIN!" rises + fades.

	Both attach to the avatar's PrimaryPart (the Marker built by
	ArenaAvatar.Build), tween for 1.4 s, then self-destroy.

	Extracted from Arena. No state of its own.
--]]

local TweenService = game:GetService("TweenService")

local ArenaPopups = {}

local function spawnRiseFade(podium, text, color)
	if not podium or not podium.avatar then return end
	local body = podium.avatar.PrimaryPart
	if not body then return end

	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(110, 32)
	bb.StudsOffset = Vector3.new(0, body.Size.Y / 2 + 5, 0)
	bb.AlwaysOnTop = true
	bb.LightInfluence = 0
	bb.Parent = body

	local label = Instance.new("TextLabel")
	label.Size = UDim2.fromScale(1, 1)
	label.BackgroundTransparency = 1
	label.Text = text
	label.Font = Enum.Font.GothamBold
	label.TextSize = 24
	label.TextColor3 = color
	label.TextStrokeTransparency = 0.2
	label.Parent = bb

	local rise = TweenService:Create(bb,
		TweenInfo.new(1.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ StudsOffset = Vector3.new(0, body.Size.Y / 2 + 10, 0) })
	local fade = TweenService:Create(label,
		TweenInfo.new(1.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ TextTransparency = 1, TextStrokeTransparency = 1 })
	rise:Play()
	fade:Play()
	task.delay(1.4, function() if bb.Parent then bb:Destroy() end end)
end

function ArenaPopups.ShowDamage(podium, amount)
	if not amount or amount <= 0 then return end
	spawnRiseFade(podium, string.format("-%d HP", amount), Color3.fromRGB(255, 90, 90))
end

function ArenaPopups.ShowWin(podium)
	spawnRiseFade(podium, "WIN!", Color3.fromRGB(120, 240, 140))
end

return ArenaPopups
