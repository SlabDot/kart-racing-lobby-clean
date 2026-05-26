--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")

local RANGE = 60
local WINDUP = 0.4
local SWAP_TIME = 0.3
local SETTLE = 0.3

local function findKartByOwner(ownerId: number): Model?
	local folder = workspace:FindFirstChild("Karts")
	if not folder then return nil end
	for _, m in folder:GetChildren() do
		if m:IsA("Model") and m:GetAttribute("OwnerUserId") == ownerId then
			return m
		end
	end
	return nil
end

local function makePortal(pos: Vector3): (Part, RBXScriptConnection)
	local p = Instance.new("Part")
	p.Shape = Enum.PartType.Cylinder
	p.Size = Vector3.new(0.3, 5, 5)
	p.Material = Enum.Material.Neon
	p.Color = Color3.fromRGB(255, 100, 200)
	p.Transparency = 0.2
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	-- Cylinder long-axis is local X; rotate so flat face is horizontal.
	p.CFrame = CFrame.new(pos) * CFrame.Angles(0, 0, math.rad(90))
	p.Parent = workspace
	local spin = 0
	local conn
	conn = RunService.Heartbeat:Connect(function(dt)
		spin += dt * 5
		p.CFrame = CFrame.new(p.Position) * CFrame.Angles(0, spin, 0) * CFrame.Angles(0, 0, math.rad(90))
	end)
	return p, conn
end

local function fadeParts(model: Model, transparency: number, time: number)
	local ti = TweenInfo.new(time, Enum.EasingStyle.Sine)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			TweenService:Create(d, ti, { Transparency = transparency }):Play()
		end
	end
end

local function playWhoosh(parent: Instance)
	local s = Instance.new("Sound")
	s.SoundId = "rbxassetid://138081500"
	s.Volume = 1
	s.Parent = parent
	s:Play()
	Debris:AddItem(s, 2)
end

return {
	Id = "FreakyFriday",
	Name = "Freaky Friday",
	Icon = "🔄",
	Description = "Swap places with the nearest opponent in range.",
	Cooldown = 20.0,
	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?)
		local activator = findKartByOwner(ownerId)
		if not activator then return end
		local actBody = activator:FindFirstChild("Body")
		if not actBody or not actBody:IsA("BasePart") then return end

		local kartsFolder = workspace:FindFirstChild("Karts")
		if not kartsFolder then return end

		local bestKart: Model? = nil
		local bestBody: BasePart? = nil
		local bestDist = RANGE
		for _, m in kartsFolder:GetChildren() do
			if m:IsA("Model") and m ~= activator and m:GetAttribute("OwnerUserId") ~= ownerId then
				local b = m:FindFirstChild("Body")
				if b and b:IsA("BasePart") then
					local d = (b.Position - actBody.Position).Magnitude
					if d < bestDist then
						bestDist = d
						bestKart = m
						bestBody = b
					end
				end
			end
		end

		if not bestKart or not bestBody then
			-- Fizzle
			local fizz = Instance.new("BillboardGui")
			fizz.Size = UDim2.new(0, 100, 0, 100)
			fizz.StudsOffset = Vector3.new(0, 5, 0)
			fizz.AlwaysOnTop = true
			fizz.Adornee = actBody
			local lbl = Instance.new("TextLabel")
			lbl.Size = UDim2.new(1, 0, 1, 0)
			lbl.BackgroundTransparency = 1
			lbl.Text = "?"
			lbl.TextScaled = true
			lbl.Font = Enum.Font.GothamBold
			lbl.TextColor3 = Color3.fromRGB(220, 220, 220)
			lbl.Parent = fizz
			fizz.Parent = actBody
			Debris:AddItem(fizz, 1)
			return
		end

		local actPos = actBody.Position
		local tgtPos = bestBody.Position

		local portalA, connA = makePortal(actPos)
		local portalB, connB = makePortal(tgtPos)

		playWhoosh(actBody)
		playWhoosh(bestBody)

		fadeParts(activator, 0.5, 0.2)
		fadeParts(bestKart, 0.5, 0.2)

		local activatorRef = activator
		local targetRef = bestKart
		local actBodyRef = actBody
		local tgtBodyRef = bestBody

		task.delay(WINDUP, function()
			if not actBodyRef.Parent or not tgtBodyRef.Parent then
				connA:Disconnect(); connB:Disconnect()
				portalA:Destroy(); portalB:Destroy()
				return
			end
			local ti = TweenInfo.new(SWAP_TIME, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
			local goalA = { CFrame = actBodyRef.CFrame.Rotation + tgtPos }
			local goalB = { CFrame = tgtBodyRef.CFrame.Rotation + actPos }
			TweenService:Create(actBodyRef, ti, goalA):Play()
			TweenService:Create(tgtBodyRef, ti, goalB):Play()

			task.delay(SWAP_TIME, function()
				if activatorRef.Parent then fadeParts(activatorRef, 0, 0.2) end
				if targetRef.Parent then fadeParts(targetRef, 0, 0.2) end

				task.delay(SETTLE, function()
					connA:Disconnect()
					connB:Disconnect()
					local fade = TweenInfo.new(0.3, Enum.EasingStyle.Quad)
					TweenService:Create(portalA, fade, { Transparency = 1 }):Play()
					TweenService:Create(portalB, fade, { Transparency = 1 }):Play()
					Debris:AddItem(portalA, 0.35)
					Debris:AddItem(portalB, 0.35)
				end)
			end)
		end)
	end,
}
