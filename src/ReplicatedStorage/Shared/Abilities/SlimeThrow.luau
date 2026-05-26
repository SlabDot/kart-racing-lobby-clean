--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local RANGE = 80
local TRAVEL_TIME = 0.4
local OVERLAY_DURATION = 3

local function findKart(ownerId: number): Model?
	local karts = workspace:FindFirstChild("Karts")
	if not karts then return nil end
	for _, k in karts:GetChildren() do
		if k:IsA("Model") and k:GetAttribute("OwnerUserId") == ownerId then
			return k
		end
	end
	return nil
end

local function nearestOpponent(ownerId: number, fromPos: Vector3): (Model?, BasePart?)
	local karts = workspace:FindFirstChild("Karts")
	if not karts then return nil, nil end
	local bestKart: Model? = nil
	local bestBody: BasePart? = nil
	local bestDist = RANGE
	for _, k in karts:GetChildren() do
		if k:IsA("Model") and k:GetAttribute("OwnerUserId") ~= ownerId then
			local b = k:FindFirstChild("Body")
			if b and b:IsA("BasePart") then
				local d = (b.Position - fromPos).Magnitude
				if d <= bestDist then
					bestDist = d
					bestKart = k
					bestBody = b
				end
			end
		end
	end
	return bestKart, bestBody
end

local function spawnSplat(pos: Vector3)
	local splat = Instance.new("Part")
	splat.Name = "SlimeSplat"
	splat.Shape = Enum.PartType.Cylinder
	splat.Size = Vector3.new(0.2, 1, 1)
	splat.Anchored = true
	splat.CanCollide = false
	splat.CanQuery = false
	splat.CanTouch = false
	splat.Material = Enum.Material.Neon
	splat.Color = Color3.fromRGB(80, 220, 80)
	splat.Transparency = 0
	-- Lay the disc flat (cylinder long axis is local X → rotate to face up).
	splat.CFrame = CFrame.new(pos) * CFrame.Angles(0, 0, math.rad(90))
	splat.Parent = workspace

	TweenService:Create(splat, TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = Vector3.new(0.2, 5, 5),
		Transparency = 1,
	}):Play()
	Debris:AddItem(splat, 0.5)
end

local function spawnLocalOverlay(lp: Player)
	local pg = lp:FindFirstChildOfClass("PlayerGui")
	if not pg then return end

	local gui = Instance.new("ScreenGui")
	gui.Name = "SlimeThrowOverlay"
	gui.IgnoreGuiInset = true
	gui.ResetOnSpawn = false
	gui.DisplayOrder = 50
	gui.Parent = pg

	local frame = Instance.new("Frame")
	frame.Size = UDim2.new(1, 0, 1, 0)
	frame.BackgroundColor3 = Color3.fromRGB(100, 220, 80)
	frame.BackgroundTransparency = 0.35
	frame.BorderSizePixel = 0
	frame.Parent = gui

	-- A few off-center blob discs sell the "splat" beyond a flat tint.
	local rng = Random.new()
	for i = 1, 3 do
		local blob = Instance.new("Frame")
		local sz = rng:NextInteger(200, 360)
		blob.Size = UDim2.fromOffset(sz, sz)
		blob.AnchorPoint = Vector2.new(0.5, 0.5)
		blob.Position = UDim2.fromScale(rng:NextNumber(0.2, 0.8), rng:NextNumber(0.2, 0.8))
		blob.BackgroundColor3 = Color3.fromRGB(60, 180, 60)
		blob.BackgroundTransparency = 0.2
		blob.BorderSizePixel = 0
		blob.Parent = frame
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(1, 0)
		corner.Parent = blob

		TweenService:Create(blob, TweenInfo.new(OVERLAY_DURATION, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
			BackgroundTransparency = 1,
		}):Play()
	end

	TweenService:Create(frame, TweenInfo.new(OVERLAY_DURATION, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {
		BackgroundTransparency = 1,
	}):Play()
	Debris:AddItem(gui, OVERLAY_DURATION + 0.1)
end

return {
	Id = "SlimeThrow",
	Name = "Slime Throw",
	Icon = "🟢",
	Description = "Launches sticky slime onto the nearest opponent's screen, obscuring their vision.",
	Cooldown = 10.0,
	OnActivated = function(ownerId: number, abilityId: string, kartModel: Model?)
		local kart = kartModel or findKart(ownerId)
		if not kart then return end
		local body = kart:FindFirstChild("Body")
		if not body or not body:IsA("BasePart") then return end

		local startPos = body.Position + Vector3.new(0, 2, 0)
		local targetKart, targetBody = nearestOpponent(ownerId, body.Position)

		local endPos: Vector3
		local targetUserId: number? = nil
		if targetKart and targetBody then
			endPos = targetBody.Position
			targetUserId = targetKart:GetAttribute("OwnerUserId") :: number
		else
			-- Fallback: lob it in front so the cast still produces a visible splat.
			endPos = body.Position + body.CFrame.LookVector * 10
		end

		local proj = Instance.new("Part")
		proj.Name = "SlimeProjectile"
		proj.Shape = Enum.PartType.Ball
		proj.Size = Vector3.new(1.5, 1.5, 1.5)
		proj.Anchored = true
		proj.CanCollide = false
		proj.CanQuery = false
		proj.CanTouch = false
		proj.Material = Enum.Material.Neon
		proj.Color = Color3.fromRGB(80, 220, 80)
		proj.CFrame = CFrame.new(startPos)
		proj.Parent = workspace
		-- targetUserId is tagged on the instance so it can be inspected from a
		-- live session if the projectile mis-tracks who it hit.
		if targetUserId then
			proj:SetAttribute("TargetUserId", targetUserId)
		end

		local tween = TweenService:Create(proj, TweenInfo.new(TRAVEL_TIME, Enum.EasingStyle.Linear), {
			CFrame = CFrame.new(endPos),
		})
		tween:Play()
		tween.Completed:Connect(function()
			spawnSplat(endPos)
			proj:Destroy()

			local lp = Players.LocalPlayer
			if lp and targetUserId and lp.UserId == targetUserId then
				spawnLocalOverlay(lp)
			end
		end)
		Debris:AddItem(proj, TRAVEL_TIME + 0.5)
	end,
}
