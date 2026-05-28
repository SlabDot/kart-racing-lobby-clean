--!strict
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))

local RANGE = 60
local WINDUP = 0.4
local SWAP_TIME = 0.3
local SETTLE = 0.3

local SWIRL_PRIMARY = Color3.fromRGB(255, 100, 200)
local SWIRL_SECONDARY = Color3.fromRGB(130, 70, 255)
local SPARK_COLOR = Color3.fromRGB(255, 220, 120)

-- Procedural swirl: spinning ring + neon pulse sphere. Synced across two
-- call sites by passing the same starT clock so both portals rotate in
-- phase.
local function spawnSwirl(parent: Instance, pos: Vector3, color: Color3, startT: number): (Part, RBXScriptConnection)
	local p = Instance.new("Part")
	p.Shape = Enum.PartType.Cylinder
	p.Size = Vector3.new(0.3, 5, 5)
	p.Material = Enum.Material.Neon
	p.Color = color
	p.Transparency = 0.2
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	-- Cylinder long-axis is local X; rotate so flat face is horizontal.
	p.CFrame = CFrame.new(pos) * CFrame.Angles(0, 0, math.rad(90))
	p.Parent = parent

	local conn
	conn = RunService.Heartbeat:Connect(function()
		if not p.Parent then return end
		local elapsed = os.clock() - startT
		p.CFrame = CFrame.new(p.Position)
			* CFrame.Angles(0, elapsed * 8, 0)
			* CFrame.Angles(0, 0, math.rad(90))
	end)

	-- Secondary expanding glow under the disc.
	VFX.burstSphere(pos, color, 1, 6, 0.45)
	VFX.burstRing(pos, color, 0.5, 5, 0.5)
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

-- Streak-trail Beam connecting two bodies via attachments. Procedural
-- fallback when no Beam asset is authored. Returns the beam so caller
-- can fade it out.
local function streakBeam(bodyA: BasePart, bodyB: BasePart, color: Color3): (Beam, Attachment, Attachment)
	local attA = Instance.new("Attachment")
	attA.Name = "FreakyFridayBeamA"
	attA.Parent = bodyA
	local attB = Instance.new("Attachment")
	attB.Name = "FreakyFridayBeamB"
	attB.Parent = bodyB

	local beam = Instance.new("Beam")
	beam.Attachment0 = attA
	beam.Attachment1 = attB
	beam.LightEmission = 1
	beam.LightInfluence = 0
	beam.FaceCamera = true
	beam.Width0 = 1.6
	beam.Width1 = 1.6
	beam.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	beam.TextureSpeed = 3
	beam.TextureLength = 2
	beam.Color = ColorSequence.new(color)
	beam.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.1),
		NumberSequenceKeypoint.new(0.5, 0.35),
		NumberSequenceKeypoint.new(1, 0.1),
	})
	beam.Parent = bodyA
	return beam, attA, attB
end

local function settlingSparks(pos: Vector3)
	for _ = 1, 8 do
		local s = Instance.new("Part")
		s.Size = Vector3.new(0.25, 0.25, 0.25)
		s.Shape = Enum.PartType.Ball
		s.Material = Enum.Material.Neon
		s.Color = SPARK_COLOR
		s.Anchored = true
		s.CanCollide = false
		s.CanQuery = false
		s.CanTouch = false
		local off = Vector3.new(math.random(-25, 25) / 10, math.random(0, 30) / 10, math.random(-25, 25) / 10)
		s.CFrame = CFrame.new(pos + off)
		s.Parent = workspace
		TweenService:Create(s, TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			Transparency = 1,
			Size = Vector3.new(0.05, 0.05, 0.05),
			CFrame = s.CFrame + Vector3.new(0, 1.5, 0),
		}):Play()
		Debris:AddItem(s, 0.6)
	end
end

local function spawnSwirlAt(pos: Vector3, color: Color3, startT: number): (Instance, RBXScriptConnection?)
	-- Try authored asset first; fall back to procedural swirl.
	local clone = Assets.spawnVFX("FreakyFriday", "Swirl", workspace, CFrame.new(pos), WINDUP + SWAP_TIME + SETTLE + 0.5)
	if clone then
		return clone, nil
	end
	local part, conn = spawnSwirl(workspace, pos, color, startT)
	return part, conn
end

return {
	Id = "FreakyFriday",
	Name = "Freaky Friday",
	Icon = "🔄",
	Description = "Swap places with the nearest opponent in range.",
	Cooldown = 20.0,
	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end
		local actBody = Karts.getBody(activator)
		if not actBody then return end

		local target, _dist = Karts.findNearestOpponent(activator, ownerId, RANGE)

		if not target then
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

		local bestKart = target.kart
		local bestBody = target.body

		local actPos = actBody.Position
		local tgtPos = bestBody.Position

		-- Shared clock so the two swirls rotate in phase.
		local syncT = os.clock()
		local swirlA, connA = spawnSwirlAt(actPos, SWIRL_PRIMARY, syncT)
		local swirlB, connB = spawnSwirlAt(tgtPos, SWIRL_SECONDARY, syncT)

		-- Chime sound at both ends.
		if not Assets.playSound("FreakyFriday", "Chime", actBody, 0.8) then
			VFX.playSound(actBody, "rbxassetid://138081500", 0.6)
		end
		Assets.playSound("FreakyFriday", "Chime", bestBody, 0.8)

		-- Streak-trail beam between the two karts. Lives only through the
		-- swap so it sells the "place swap" visually.
		local beam, beamA, beamB = streakBeam(actBody, bestBody, SWIRL_PRIMARY)

		fadeParts(activator, 0.5, 0.2)
		fadeParts(bestKart, 0.5, 0.2)

		local activatorRef = activator
		local targetRef = bestKart
		local actBodyRef = actBody
		local tgtBodyRef = bestBody

		task.delay(WINDUP, function()
			if not actBodyRef.Parent or not tgtBodyRef.Parent then
				if connA then connA:Disconnect() end
				if connB then connB:Disconnect() end
				swirlA:Destroy()
				swirlB:Destroy()
				beam:Destroy()
				beamA:Destroy()
				beamB:Destroy()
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

				-- Post-swap settling sparks at each kart's NEW position.
				if actBodyRef.Parent then settlingSparks(actBodyRef.Position) end
				if tgtBodyRef.Parent then settlingSparks(tgtBodyRef.Position) end

				-- Fade the streak beam out as karts settle.
				TweenService:Create(beam, TweenInfo.new(SETTLE, Enum.EasingStyle.Sine), {
					Width0 = 0,
					Width1 = 0,
				}):Play()

				task.delay(SETTLE, function()
					if connA then connA:Disconnect() end
					if connB then connB:Disconnect() end
					local fade = TweenInfo.new(0.3, Enum.EasingStyle.Quad)
					if swirlA:IsA("BasePart") then
						TweenService:Create(swirlA, fade, { Transparency = 1 }):Play()
					end
					if swirlB:IsA("BasePart") then
						TweenService:Create(swirlB, fade, { Transparency = 1 }):Play()
					end
					Debris:AddItem(swirlA, 0.35)
					Debris:AddItem(swirlB, 0.35)
					Debris:AddItem(beam, 0.35)
					Debris:AddItem(beamA, 0.4)
					Debris:AddItem(beamB, 0.4)
				end)
			end)
		end)
	end,
}
