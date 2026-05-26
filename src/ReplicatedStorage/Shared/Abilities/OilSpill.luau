--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local DROP_BEHIND = 8
local PUDDLE_LIFETIME = 8
local TRIGGER_RADIUS = 5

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

local function wobbleKart(kart: Model)
	local body = kart:FindFirstChild("Body")
	if not body or not body:IsA("BasePart") then return end
	local origCFrame = body.CFrame

	-- Oscillate ±15° around Y once.
	task.spawn(function()
		local left = origCFrame * CFrame.Angles(0, math.rad(15), 0)
		local right = origCFrame * CFrame.Angles(0, math.rad(-15), 0)
		local t1 = TweenService:Create(body, TweenInfo.new(0.1, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), { CFrame = left })
		t1:Play(); t1.Completed:Wait()
		if not body.Parent then return end
		local t2 = TweenService:Create(body, TweenInfo.new(0.15, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { CFrame = right })
		t2:Play(); t2.Completed:Wait()
		if not body.Parent then return end
		TweenService:Create(body, TweenInfo.new(0.1, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { CFrame = origCFrame }):Play()
	end)

	-- Attribute so other systems can later read it.
	kart:SetAttribute("OilStunUntil", os.clock() + 1.5)
end

return {
	Id = "OilSpill",
	Name = "Oil Spill",
	Icon = "🛢️",
	Description = "Spill slippery oil. Cars driving through lose traction.",
	Cooldown = 7.0,
	OnActivated = function(ownerId: number, abilityId: string, kartModel: Model?)
		local kart = kartModel or findKart(ownerId)
		if not kart then return end
		local body = kart:FindFirstChild("Body")
		if not body or not body:IsA("BasePart") then return end

		local behind = body.CFrame.LookVector * -DROP_BEHIND
		local spawnPos = body.Position + behind - Vector3.new(0, 1, 0)

		local puddle = Instance.new("Part")
		puddle.Name = "OilSpill"
		puddle.Size = Vector3.new(5, 0.2, 8) -- width X, height Y, length Z (aligned with LookVector)
		puddle.Anchored = true
		puddle.CanCollide = false
		puddle.CanQuery = true
		puddle.Material = Enum.Material.SmoothPlastic
		puddle.Color = Color3.fromRGB(20, 25, 30)
		puddle.Transparency = 0.2
		-- Align long axis with the kart's facing direction.
		puddle.CFrame = CFrame.new(spawnPos, spawnPos + body.CFrame.LookVector)
		puddle.Parent = workspace

		Debris:AddItem(puddle, PUDDLE_LIFETIME)

		-- Subtle pulsing sheen loop.
		task.spawn(function()
			while puddle.Parent do
				local up = TweenService:Create(puddle, TweenInfo.new(0.5, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { Transparency = 0.4 })
				up:Play(); up.Completed:Wait()
				if not puddle.Parent then return end
				local down = TweenService:Create(puddle, TweenInfo.new(0.5, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { Transparency = 0.2 })
				down:Play(); down.Completed:Wait()
			end
		end)

		local affected: { [number]: boolean } = {}
		local conn: RBXScriptConnection? = nil

		puddle.Destroying:Connect(function()
			if conn then conn:Disconnect(); conn = nil end
		end)

		conn = RunService.Heartbeat:Connect(function()
			if not puddle.Parent then return end
			local karts = workspace:FindFirstChild("Karts")
			if not karts then return end
			local puddlePos = puddle.Position
			for _, k in karts:GetChildren() do
				if k:IsA("Model") then
					local oid = k:GetAttribute("OwnerUserId")
					if typeof(oid) == "number" and oid ~= ownerId and not affected[oid] then
						local kBody = k:FindFirstChild("Body")
						if kBody and kBody:IsA("BasePart") then
							if (kBody.Position - puddlePos).Magnitude <= TRIGGER_RADIUS then
								affected[oid] = true
								wobbleKart(k)
							end
						end
					end
				end
			end
		end)
	end,
}
