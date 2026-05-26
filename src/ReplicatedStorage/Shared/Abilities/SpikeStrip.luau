--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local DROP_BEHIND = 8
local STRIP_LIFETIME = 12
local SPIKE_COUNT = 6
local SPIKE_SPACING = 1
local TRIGGER_RADIUS = 3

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

local function joltKart(kart: Model)
	local body = kart:FindFirstChild("Body")
	if not body or not body:IsA("BasePart") then return end
	local origCFrame = body.CFrame
	local origColor = body.Color

	body.Color = Color3.fromRGB(255, 50, 50)
	task.delay(0.1, function()
		if body.Parent then body.Color = origColor end
	end)

	-- Backward jolt relative to the kart's facing.
	local back = origCFrame * CFrame.new(0, 0, 2)
	local out = TweenService:Create(body, TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), { CFrame = back })
	out:Play()
	out.Completed:Connect(function()
		if not body.Parent then return end
		TweenService:Create(body, TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.In), { CFrame = origCFrame }):Play()
	end)
end

return {
	Id = "SpikeStrip",
	Name = "Spike Strip",
	Icon = "🔩",
	Description = "Lay a strip of spikes across the road. Damages and slows opponents.",
	Cooldown = 7.0,
	OnActivated = function(ownerId: number, abilityId: string, kartModel: Model?)
		local kart = kartModel or findKart(ownerId)
		if not kart then return end
		local body = kart:FindFirstChild("Body")
		if not body or not body:IsA("BasePart") then return end

		local lookVec = body.CFrame.LookVector
		local rightVec = body.CFrame.RightVector
		local behind = lookVec * -DROP_BEHIND
		local centerPos = body.Position + behind

		local container = Instance.new("Model")
		container.Name = "SpikeStrip"
		container.Parent = workspace

		local spikes: { BasePart } = {}
		-- Place 6 spikes perpendicular to facing, centered on centerPos.
		local halfRange = (SPIKE_COUNT - 1) / 2
		for i = 1, SPIKE_COUNT do
			local offset = (i - 1 - halfRange) * SPIKE_SPACING
			local pos = centerPos + rightVec * offset
			local spike = Instance.new("Part")
			spike.Name = "Spike" .. i
			spike.Size = Vector3.new(1, 1, 1)
			spike.Anchored = true
			spike.CanCollide = false
			spike.CanQuery = true
			spike.Material = Enum.Material.Metal
			spike.Color = Color3.fromRGB(140, 140, 150)
			spike.Reflectance = 0.3
			-- Tilt 45° so a 1x1x1 part reads as a sharp point.
			spike.CFrame = CFrame.new(pos) * CFrame.Angles(math.rad(45), 0, math.rad(45))
			spike.Parent = container
			table.insert(spikes, spike)
		end

		Debris:AddItem(container, STRIP_LIFETIME)

		local affected: { [number]: boolean } = {}
		local conn: RBXScriptConnection? = nil

		container.Destroying:Connect(function()
			if conn then conn:Disconnect(); conn = nil end
		end)

		conn = RunService.Heartbeat:Connect(function()
			if not container.Parent then return end
			local karts = workspace:FindFirstChild("Karts")
			if not karts then return end
			for _, k in karts:GetChildren() do
				if k:IsA("Model") then
					local oid = k:GetAttribute("OwnerUserId")
					if typeof(oid) == "number" and oid ~= ownerId and not affected[oid] then
						local kBody = k:FindFirstChild("Body")
						if kBody and kBody:IsA("BasePart") then
							local kPos = kBody.Position
							for _, spike in spikes do
								if (spike.Position - kPos).Magnitude <= TRIGGER_RADIUS then
									affected[oid] = true
									joltKart(k)
									break
								end
							end
						end
					end
				end
			end
		end)
	end,
}
