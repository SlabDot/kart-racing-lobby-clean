--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

local Players = game:GetService("Players")
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local RANGE = 80
local DURATION = 4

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

local function sparkFizzle(body: BasePart)
	for i = 1, 6 do
		local s = Instance.new("Part")
		s.Size = Vector3.new(0.25, 0.25, 0.25)
		s.Material = Enum.Material.Neon
		s.Color = Color3.fromRGB(255, 180, 60)
		s.Anchored = true
		s.CanCollide = false
		s.CanQuery = false
		s.CanTouch = false
		local off = Vector3.new(math.random(-15, 15) / 10, math.random(0, 20) / 10, math.random(-15, 15) / 10)
		s.CFrame = CFrame.new(body.Position + off)
		s.Parent = workspace
		TweenService:Create(s, TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Transparency = 1,
			Size = Vector3.new(0.05, 0.05, 0.05),
		}):Play()
		Debris:AddItem(s, 0.4)
	end
end

return {
	Id = "CutTheBrakes",
	Name = "Cut the Brakes",
	Icon = "🛑",
	Description = "Disables a nearby opponent's brakes for a few seconds.",
	Cooldown = 12.0,
	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?)
		local activator = findKartByOwner(ownerId)
		if not activator then return end
		local activatorBody = activator:FindFirstChild("Body")
		if not activatorBody or not activatorBody:IsA("BasePart") then return end

		local kartsFolder = workspace:FindFirstChild("Karts")
		if not kartsFolder then return end

		local bestKart: Model? = nil
		local bestBody: BasePart? = nil
		local bestDist = RANGE
		for _, m in kartsFolder:GetChildren() do
			if m:IsA("Model") and m ~= activator and m:GetAttribute("OwnerUserId") ~= ownerId then
				local b = m:FindFirstChild("Body")
				if b and b:IsA("BasePart") then
					local d = (b.Position - activatorBody.Position).Magnitude
					if d < bestDist then
						bestDist = d
						bestKart = m
						bestBody = b
					end
				end
			end
		end

		if not bestKart or not bestBody then
			sparkFizzle(activatorBody)
			return
		end

		bestKart:SetAttribute("BrakesCutUntil", os.clock() + DURATION)

		-- Marker billboard above target
		local marker = Instance.new("BillboardGui")
		marker.Name = "BrakesCutMarker"
		marker.Size = UDim2.new(0, 100, 0, 100)
		marker.StudsOffset = Vector3.new(0, 5, 0)
		marker.AlwaysOnTop = true
		marker.Adornee = bestBody
		local lbl = Instance.new("TextLabel")
		lbl.Size = UDim2.new(1, 0, 1, 0)
		lbl.BackgroundTransparency = 1
		lbl.Text = "⛔"
		lbl.TextScaled = true
		lbl.Font = Enum.Font.GothamBold
		lbl.TextColor3 = Color3.fromRGB(255, 50, 50)
		lbl.Parent = marker
		marker.Parent = bestBody
		Debris:AddItem(marker, DURATION)

		-- Red lightning-bolt-like beam between activator and target
		local a = activatorBody.Position
		local b = bestBody.Position
		local dist = (b - a).Magnitude
		if dist > 0.01 then
			local bolt = Instance.new("Part")
			bolt.Anchored = true
			bolt.CanCollide = false
			bolt.CanQuery = false
			bolt.CanTouch = false
			bolt.Material = Enum.Material.Neon
			bolt.Color = Color3.fromRGB(255, 60, 60)
			bolt.Size = Vector3.new(0.3, 0.3, dist)
			local mid = (a + b) * 0.5
			bolt.CFrame = CFrame.lookAt(mid, b)
			bolt.Parent = workspace
			TweenService:Create(bolt, TweenInfo.new(0.3, Enum.EasingStyle.Linear), { Transparency = 1 }):Play()
			Debris:AddItem(bolt, 0.35)
		end

		-- Victim-local full-screen flash
		local lp = Players.LocalPlayer
		if lp and bestKart:GetAttribute("OwnerUserId") == lp.UserId then
			local pg = lp:FindFirstChildOfClass("PlayerGui")
			if pg then
				local sg = Instance.new("ScreenGui")
				sg.Name = "BrakesCutFlash"
				sg.IgnoreGuiInset = true
				sg.ResetOnSpawn = false
				sg.Parent = pg
				local frame = Instance.new("Frame")
				frame.Size = UDim2.fromScale(1, 1)
				frame.BackgroundColor3 = Color3.fromRGB(255, 50, 50)
				frame.BackgroundTransparency = 0.6
				frame.BorderSizePixel = 0
				frame.Parent = sg
				local ti = TweenInfo.new(0.5, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, 3, true)
				TweenService:Create(frame, ti, { BackgroundTransparency = 0.85 }):Play()
				Debris:AddItem(sg, 2)
			end
		end
	end,
}
