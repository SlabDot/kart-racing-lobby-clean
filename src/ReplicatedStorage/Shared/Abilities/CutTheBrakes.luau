--!strict
local Players = game:GetService("Players")
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Targeting = require(script.Parent.Util:WaitForChild("Targeting"))

local RANGE = 80
local DURATION = 4

-- Attribute-backed token: a second CutTheBrakes onto the same target
-- should not have its trail despawned early by the first one's timer.
local TOKEN_ATTR = "CutTheBrakes_Token"

local function sparkFizzle(body: BasePart)
	for _ = 1, 6 do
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

local function nextToken(model: Model): number
	local cur = model:GetAttribute(TOKEN_ATTR)
	local n = (if typeof(cur) == "number" then cur else 0) + 1
	model:SetAttribute(TOKEN_ATTR, n)
	return n
end

local function tokenStillCurrent(model: Model, token: number): boolean
	return model:GetAttribute(TOKEN_ATTR) == token
end

-- Procedural grinding-skid trail: ride a particle emitter on the target
-- body. Returns the holder so caller can dispose at status end.
local function attachSkidTrail(body: BasePart, skinId: string?): Instance
	local holder = Assets.get("CutTheBrakes", "VFX/SkidTrail", skinId)
	if holder then
		if holder:IsA("Attachment") then
			holder.Parent = body
		elseif holder:IsA("BasePart") then
			holder.Anchored = false
			holder.CanCollide = false
			holder.CanQuery = false
			holder.CanTouch = false
			holder.CFrame = body.CFrame
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = body
			weld.Part1 = holder
			weld.Parent = holder
			holder.Parent = workspace
		else
			holder.Parent = body
		end
		return holder
	end

	-- Procedural fallback: two attachments low at the rear corners with
	-- screech-orange particle emitters, gathered under one Folder so a
	-- single Destroy cleans everything.
	local container = Instance.new("Folder")
	container.Name = "CutTheBrakesSkid"
	container.Parent = body

	for _, side in { -1, 1 } do
		local att = Instance.new("Attachment")
		att.Name = "SkidAtt"
		-- Why: parented under the container Folder so cleanup is one
		-- Destroy; WorldPosition tracks the body via attribute-driven
		-- update below.
		att.Position = Vector3.new(side * 1.5, -1.2, 1.5)
		att.Parent = body

		-- Tag for cleanup discovery.
		att:SetAttribute("_CTB_Trail", true)

		local pe = Instance.new("ParticleEmitter")
		pe.Texture = "rbxasset://textures/particles/smoke_main.dds"
		pe.Color = ColorSequence.new({
			ColorSequenceKeypoint.new(0, Color3.fromRGB(255, 200, 80)),
			ColorSequenceKeypoint.new(0.5, Color3.fromRGB(255, 100, 40)),
			ColorSequenceKeypoint.new(1, Color3.fromRGB(80, 60, 60)),
		})
		pe.Transparency = NumberSequence.new({
			NumberSequenceKeypoint.new(0, 0.2),
			NumberSequenceKeypoint.new(1, 1),
		})
		pe.Lifetime = NumberRange.new(0.4, 0.7)
		pe.Rate = 50
		pe.Size = NumberSequence.new(0.8, 0.1)
		pe.Speed = NumberRange.new(2, 5)
		pe.SpreadAngle = Vector2.new(35, 35)
		pe.LightEmission = 0.6
		pe.Rotation = NumberRange.new(0, 360)
		pe.Acceleration = Vector3.new(0, -4, 0)
		pe.Parent = att
	end

	return container
end

local function disposeSkidTrail(body: BasePart?, holder: Instance)
	-- Stop all emitters first so in-flight particles fade naturally.
	if body and body.Parent then
		for _, c in body:GetChildren() do
			if c:IsA("Attachment") and c:GetAttribute("_CTB_Trail") then
				for _, d in c:GetDescendants() do
					if d:IsA("ParticleEmitter") then d.Enabled = false end
				end
				Debris:AddItem(c, 1.2)
			end
		end
	end
	for _, d in holder:GetDescendants() do
		if d:IsA("ParticleEmitter") then d.Enabled = false end
	end
	Debris:AddItem(holder, 1.2)
end

return {
	Id = "CutTheBrakes",
	Name = "Cut the Brakes",
	Icon = "🛑",
	Description = "Disables a nearby opponent's brakes for a few seconds.",
	Cooldown = 12.0,
	-- Enemy-only: needs an opponent in range. Refuse (no wasted cooldown) and
	-- lock the chosen target so the server effect and every client's VFX agree
	-- on WHO got their brakes cut instead of each re-picking a nearest.
	CanActivate = function(ownerId: number): (boolean, string?)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return false, "no-kart" end
		local target = Karts.findNearestOpponent(activator, ownerId, RANGE)
		if not target then return false, "no-target" end
		Targeting.stampLockedTarget(activator, "CutTheBrakes", target.kart)
		return true
	end,
	-- Authoritative gameplay: stamp the BrakesCut effect on the locked target.
	-- The victim's own integrator reads it (via Effects.apply) and ignores
	-- brake/reverse input for the window. This is the ONLY thing that actually
	-- disables the brakes -- OnActivated below is purely cosmetic.
	OnServerActivated = function(ownerId: number)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end
		local target = Targeting.getLockedTarget(activator, "CutTheBrakes")
		if not target then return end
		Effects.brakesCut(target, DURATION)
	end,
	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end
		local activatorBody = Karts.getBody(activator)
		if not activatorBody then return end

		-- Read the opponent CanActivate locked; re-resolve nearest as a safety
		-- net (lock not yet replicated / target despawned).
		local bestKart = Targeting.getLockedTarget(activator, "CutTheBrakes")
		local bestBody = if bestKart then Karts.getBody(bestKart) else nil
		if not bestBody then
			local nearest = Karts.findNearestOpponent(activator, ownerId, RANGE)
			if nearest then
				bestKart = nearest.kart
				bestBody = nearest.body
			end
		end
		if not bestKart or not bestBody then
			sparkFizzle(activatorBody)
			return
		end

		-- Skin overlay for the activator's CutTheBrakes VFX/SFX (nil = default).
		local skinId = Karts.getSkin(activator, "CutTheBrakes")

		local myToken = nextToken(bestKart)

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

		-- Brake-light flash: kart briefly tints red.
		VFX.kartFlash(bestKart, Color3.fromRGB(255, 40, 40), 0.5)

		-- Screechy sound + asset hook.
		Assets.playSoundWithFallback("CutTheBrakes", "Screech", bestBody, 0.8, "rbxassetid://138081500", 0.7, skinId)

		-- Skid trail rides the body for the duration.
		local trailHolder = attachSkidTrail(bestBody, skinId)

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

		-- Despawn trail when status ends — but only if WE are still the
		-- current effect on this target. A later CutTheBrakes would have
		-- bumped the token and own the trail now.
		task.delay(DURATION, function()
			if not tokenStillCurrent(bestKart, myToken) then return end
			disposeSkidTrail(bestBody, trailHolder)
		end)
	end,
}
