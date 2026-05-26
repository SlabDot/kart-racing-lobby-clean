--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Debris = game:GetService("Debris")

local FUSE_TIME = 2.0
local DROP_BEHIND = 8
local EXPLOSION_RADIUS = 18
local EXPLOSION_PEAK = 20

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

local function knockbackKart(kart: Model)
	local body = kart:FindFirstChild("Body")
	if not body or not body:IsA("BasePart") then return end
	local origColor = body.Color
	local origCFrame = body.CFrame
	body.Color = Color3.fromRGB(255, 80, 60)
	local up = TweenService:Create(body, TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		CFrame = origCFrame * CFrame.new(0, 6, 0),
	})
	up:Play()
	up.Completed:Connect(function()
		if not body.Parent then return end
		local down = TweenService:Create(body, TweenInfo.new(0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {
			CFrame = origCFrame,
			Color = origColor,
		})
		down:Play()
	end)
end

return {
	Id = "TNTDrop",
	Name = "TNT Drop",
	Icon = "💣",
	Description = "Drop an explosive crate behind your kart. Knocks back nearby opponents.",
	Cooldown = 6.0,
	OnActivated = function(ownerId: number, abilityId: string, kartModel: Model?)
		local kart = kartModel or findKart(ownerId)
		if not kart then return end
		local body = kart:FindFirstChild("Body")
		if not body or not body:IsA("BasePart") then return end

		local behind = body.CFrame.LookVector * -DROP_BEHIND
		local spawnPos = body.Position + behind + Vector3.new(0, 1, 0)

		local crate = Instance.new("Part")
		crate.Name = "TNTCrate"
		crate.Size = Vector3.new(4, 4, 4)
		crate.Anchored = true
		crate.CanCollide = false
		crate.CanQuery = true
		crate.Material = Enum.Material.Wood
		crate.Color = Color3.fromRGB(120, 70, 30)
		crate.CFrame = CFrame.new(spawnPos)
		crate.Parent = workspace

		local billboard = Instance.new("BillboardGui")
		billboard.Size = UDim2.new(0, 80, 0, 30)
		billboard.StudsOffset = Vector3.new(0, 3, 0)
		billboard.AlwaysOnTop = true
		billboard.Parent = crate

		local label = Instance.new("TextLabel")
		label.Size = UDim2.new(1, 0, 1, 0)
		label.BackgroundColor3 = Color3.fromRGB(120, 70, 30)
		label.BackgroundTransparency = 0.2
		label.TextColor3 = Color3.fromRGB(255, 40, 40)
		label.TextScaled = true
		label.Font = Enum.Font.GothamBlack
		label.Text = "TNT"
		label.Parent = billboard

		-- Blink the crate label faster as fuse counts down.
		task.spawn(function()
			local elapsed = 0
			local on = false
			while elapsed < FUSE_TIME and crate.Parent do
				-- Blink rate accelerates: 0.5s → 0.1s
				local frac = elapsed / FUSE_TIME
				local interval = 0.5 - frac * 0.4
				on = not on
				label.BackgroundColor3 = if on
					then Color3.fromRGB(255, 140, 30)
					else Color3.fromRGB(120, 70, 30)
				task.wait(interval)
				elapsed += interval
			end
		end)

		task.delay(FUSE_TIME, function()
			if not crate.Parent then return end
			local detonationPos = crate.Position

			-- Expanding neon sphere visual.
			local boom = Instance.new("Part")
			boom.Name = "TNTExplosion"
			boom.Shape = Enum.PartType.Ball
			boom.Size = Vector3.new(1, 1, 1)
			boom.Anchored = true
			boom.CanCollide = false
			boom.CanQuery = false
			boom.Material = Enum.Material.Neon
			boom.Color = Color3.fromRGB(255, 140, 30)
			boom.Transparency = 0
			boom.CFrame = CFrame.new(detonationPos)
			boom.Parent = workspace

			local sound = Instance.new("Sound")
			sound.SoundId = "rbxassetid://138081500"
			sound.Volume = 1
			sound.Parent = boom
			sound:Play()

			TweenService:Create(boom, TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
				Size = Vector3.new(EXPLOSION_PEAK, EXPLOSION_PEAK, EXPLOSION_PEAK),
				Transparency = 1,
				Color = Color3.fromRGB(255, 60, 20),
			}):Play()
			Debris:AddItem(boom, 0.6)

			-- Knock back nearby opponents.
			local karts = workspace:FindFirstChild("Karts")
			if karts then
				for _, k in karts:GetChildren() do
					if k:IsA("Model") and k:GetAttribute("OwnerUserId") ~= ownerId then
						local kBody = k:FindFirstChild("Body")
						if kBody and kBody:IsA("BasePart") then
							if (kBody.Position - detonationPos).Magnitude <= EXPLOSION_RADIUS then
								knockbackKart(k)
							end
						end
					end
				end
			end

			crate:Destroy()
		end)
	end,
}
