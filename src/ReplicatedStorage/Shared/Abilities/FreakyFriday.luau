--!strict
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Targeting = require(script.Parent.Util:WaitForChild("Targeting"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))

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

-- Dematerialize/rematerialize without clobbering parts that are meant to be
-- invisible (the kart's _overlapProbe and hitboxViz both ship Transparency=1).
-- fadeOut snapshots each part's current transparency before tweening to 1;
-- fadeIn restores that snapshot instead of forcing 0, so the collision probe
-- doesn't pop into view after a swap.
local FADE_ATTR = "FreakyFridayOrigTransparency"

local function fadeOut(model: Model, time: number)
	local ti = TweenInfo.new(time, Enum.EasingStyle.Sine)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			if d:GetAttribute(FADE_ATTR) == nil then
				d:SetAttribute(FADE_ATTR, d.Transparency)
			end
			TweenService:Create(d, ti, { Transparency = 1 }):Play()
		end
	end
end

local function fadeIn(model: Model, time: number)
	local ti = TweenInfo.new(time, Enum.EasingStyle.Sine)
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			local orig = d:GetAttribute(FADE_ATTR)
			local target = if typeof(orig) == "number" then orig else 0
			TweenService:Create(d, ti, { Transparency = target }):Play()
			d:SetAttribute(FADE_ATTR, nil)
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

local function spawnSwirlAt(pos: Vector3, color: Color3, startT: number, skinId: string?): (Instance, RBXScriptConnection?)
	-- Try authored asset first (skin overlay wins); fall back to procedural swirl.
	local clone = Assets.spawnVFX("FreakyFriday", "Swirl", workspace, CFrame.new(pos), WINDUP + SWAP_TIME + SETTLE + 0.5, skinId)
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
	-- Enemy-only: needs an opponent in range. Refuse (no wasted cooldown — a
	-- 20s swap is expensive to throw away on empty air) and lock the chosen
	-- target so the server swap and every client's portal VFX agree on WHO we
	-- swap with, instead of each independently re-running findNearestOpponent
	-- (which can race / drift and pick different karts on server vs client).
	CanActivate = function(ownerId: number): (boolean, string?)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return false, "no-kart" end
		local target = Karts.findNearestOpponent(activator, ownerId, RANGE)
		if not target then return false, "no-target" end
		Targeting.stampLockedTarget(activator, "FreakyFriday", target.kart)
		return true
	end,
	-- Authoritative swap. The position swap can't be done by the client tween
	-- (each kart is driver-simulated, so a Body.CFrame tween gets overwritten by
	-- the owner's integrator and snaps back). Instead we stamp a one-shot
	-- Teleport effect on BOTH karts at each other's current spot; each owner's
	-- OwnKartView consumes it and hard-sets its own state.position. Fired at the
	-- WINDUP mark so it lands when the portal VFX peaks. Runs once on the server.
	OnServerActivated = function(ownerId: number)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end
		local actBody = Karts.getBody(activator)
		if not actBody then return end
		-- Use the CanActivate-locked target so server + clients swap the SAME
		-- kart; re-resolve nearest only as a safety net (target despawned).
		local lockedKart = Targeting.getLockedTarget(activator, "FreakyFriday")
		local lockedBody = if lockedKart then Karts.getBody(lockedKart) else nil
		local targetKart: Model
		local targetBody: BasePart
		if lockedKart and lockedBody then
			targetKart = lockedKart
			targetBody = lockedBody
		else
			local nearest = Karts.findNearestOpponent(activator, ownerId, RANGE)
			if not nearest then return end
			targetKart = nearest.kart
			targetBody = nearest.body
		end

		-- Snapshot the spots now (matches where the client paints the portals);
		-- swap to those even if a kart drifts a little during the windup.
		local actPos = actBody.Position
		local tgtPos = targetBody.Position

		task.delay(WINDUP, function()
			if not actBody.Parent or not targetBody.Parent then return end
			-- Keep each kart's own heading (yaw = nil): swap positions, not facing.
			Effects.teleport(activator, tgtPos)
			Effects.teleport(targetKart, actPos)
		end)
	end,
	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?)
		local activator = Karts.findByOwner(ownerId)
		if not activator then return end
		local actBody = Karts.getBody(activator)
		if not actBody then return end

		-- Prefer the CanActivate-locked target so the portals paint over the
		-- SAME kart the server swaps; re-resolve nearest only if the lock hasn't
		-- replicated yet / the target despawned.
		local bestKart = Targeting.getLockedTarget(activator, "FreakyFriday")
		local bestBody = if bestKart then Karts.getBody(bestKart) else nil
		if not bestKart or not bestBody then
			local nearest = Karts.findNearestOpponent(activator, ownerId, RANGE)
			if nearest then
				bestKart = nearest.kart
				bestBody = nearest.body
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

		-- One scope owns every spawned Instance + Heartbeat connection so an
		-- early abort (kart despawns mid-swap) folds the whole effect up
		-- instead of leaking a per-frame swirl spin closure.
		local scope = Scope.new()

		-- Skin overlay for the activator's portals/chime (nil = default look).
		local skinId = Karts.getSkin(activator, "FreakyFriday")

		-- Shared clock so the two swirls rotate in phase.
		local syncT = os.clock()
		local swirlA, connA = spawnSwirlAt(actPos, SWIRL_PRIMARY, syncT, skinId)
		local swirlB, connB = spawnSwirlAt(tgtPos, SWIRL_SECONDARY, syncT, skinId)
		scope:Add(swirlA)
		scope:Add(swirlB)
		if connA then scope:Add(connA) end
		if connB then scope:Add(connB) end

		-- Chime sound at both ends.
		Assets.playSoundWithFallback("FreakyFriday", "Chime", actBody, 0.8, "rbxassetid://138081500", 0.6, skinId)
		Assets.playSound("FreakyFriday", "Chime", bestBody, 0.8, skinId)

		-- Streak-trail beam between the two karts. Lives only through the
		-- swap so it sells the "place swap" visually.
		local beam, beamA, beamB = streakBeam(actBody, bestBody, SWIRL_PRIMARY)
		scope:Add(beam)
		scope:Add(beamA)
		scope:Add(beamB)

		-- Hard backstop: whatever the staged tweens do, the scope tears down
		-- every Instance + connection once the full sequence window has
		-- elapsed (with a little slack for the trailing fade tweens).
		scope:CleanAfter(WINDUP + SWAP_TIME + SETTLE + 0.5)

		-- Dematerialize fully over the windup. The authoritative swap (server
		-- Teleport effect) fires at the same WINDUP mark while both karts are
		-- invisible, so the position jump is hidden — reads as a portal blink
		-- rather than a teleport pop.
		fadeOut(activator, WINDUP)
		fadeOut(bestKart, WINDUP)

		local activatorRef = activator
		local targetRef = bestKart
		local actBodyRef = actBody
		local tgtBodyRef = bestBody

		task.delay(WINDUP, function()
			if not actBodyRef.Parent or not tgtBodyRef.Parent then
				-- A kart despawned during the windup: fold the whole effect up.
				scope:Clean()
				return
			end
			-- No client-side body move here. The server's Teleport effect
			-- (stamped at this same WINDUP mark) hard-sets each kart's
			-- authoritative position and that replicates; tweening Body.CFrame
			-- here would just fight the owner's integrator and snap back.

			task.delay(SWAP_TIME, function()
				if activatorRef.Parent then fadeIn(activatorRef, 0.2) end
				if targetRef.Parent then fadeIn(targetRef, 0.2) end

				-- Post-swap settling sparks at each kart's NEW position.
				if actBodyRef.Parent then settlingSparks(actBodyRef.Position) end
				if tgtBodyRef.Parent then settlingSparks(tgtBodyRef.Position) end

				-- Fade the streak beam out as karts settle.
				TweenService:Create(beam, TweenInfo.new(SETTLE, Enum.EasingStyle.Sine), {
					Width0 = 0,
					Width1 = 0,
				}):Play()

				task.delay(SETTLE, function()
					-- Stop the spin so the swirls fade out cleanly, then let
					-- scope:CleanAfter own the actual Destroy (registered above).
					if connA then connA:Disconnect() end
					if connB then connB:Disconnect() end
					local fade = TweenInfo.new(0.3, Enum.EasingStyle.Quad)
					if swirlA:IsA("BasePart") then
						TweenService:Create(swirlA, fade, { Transparency = 1 }):Play()
					end
					if swirlB:IsA("BasePart") then
						TweenService:Create(swirlB, fade, { Transparency = 1 }):Play()
					end
				end)
			end)
		end)
	end,
}
