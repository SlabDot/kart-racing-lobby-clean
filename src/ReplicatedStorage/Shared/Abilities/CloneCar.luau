--!strict
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")

local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))

local LIFETIME = 10
local ECHO_COLOR = Color3.fromRGB(255, 170, 60)

-- Build a procedural "echo" attachment that rides the clone body so it
-- visibly leaves a trail of warm sparks. Returned so the despawn pass
-- can disable + clean it.
local function makeEchoAttachment(cloneBody: BasePart): Instance
	local att = Instance.new("Attachment")
	att.Name = "CloneCar_Echo"
	att.Parent = cloneBody

	local pe = Instance.new("ParticleEmitter")
	pe.Texture = "rbxasset://textures/particles/smoke_main.dds"
	pe.Color = ColorSequence.new({
		ColorSequenceKeypoint.new(0, ECHO_COLOR),
		ColorSequenceKeypoint.new(1, Color3.fromRGB(120, 60, 20)),
	})
	pe.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.45),
		NumberSequenceKeypoint.new(1, 1),
	})
	pe.Lifetime = NumberRange.new(0.5, 1.0)
	pe.Rate = 18
	pe.Size = NumberSequence.new(0.6, 2.4)
	pe.Speed = NumberRange.new(0.5, 2)
	pe.SpreadAngle = Vector2.new(90, 90)
	pe.LightEmission = 0.35
	pe.Parent = att

	local spark = Instance.new("ParticleEmitter")
	spark.Texture = "rbxasset://textures/particles/sparkles_main.dds"
	spark.Color = ColorSequence.new(ECHO_COLOR)
	spark.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.3),
		NumberSequenceKeypoint.new(1, 1),
	})
	spark.Lifetime = NumberRange.new(0.3, 0.6)
	spark.Rate = 12
	spark.Size = NumberSequence.new(0.25, 0.05)
	spark.Speed = NumberRange.new(0.2, 1.0)
	spark.SpreadAngle = Vector2.new(160, 160)
	spark.LightEmission = 0.7
	spark.Parent = att

	return att
end

-- Independent kinematic model. The clone is NOT slaved to the activator's
-- pose; it tracks its own position, yaw, and forward speed, and only uses
-- the activator's pose to pick waypoints. This is what makes it read as
-- "another driver" rather than a welded shadow.
local TOP_SPEED = 110           -- studs/s, near a default kart
local ACCEL = 90                -- studs/s^2 toward target speed
local DECEL = 140               -- studs/s^2 when slowing
local MAX_TURN_RATE = math.rad(220) -- rad/s ceiling so it doesn't snap
local WAYPOINT_REACHED = 6      -- studs — switch to next waypoint when this close

-- Behavior tuning
local CRUISE_OFFSET_MIN = 12    -- lateral lane width when cruising
local CRUISE_OFFSET_MAX = 22
local CRUISE_LEAD = 8           -- studs ahead of the activator
local SPRINT_LEAD = 40          -- studs way out front
local TAIL_TRAIL = -18          -- studs behind
local JOUST_OVERSHOOT = -6      -- aim slightly past the activator (collision dodge)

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

local function clamp01(v: number): number
	if v < 0 then return 0 end
	if v > 1 then return 1 end
	return v
end

local function tintPart(p: BasePart)
	-- Warm orange tint so the decoy is visually distinct on contact
	local c = p.Color
	p.Color = Color3.new(clamp01(c.R * 1.15), clamp01(c.G * 0.75), clamp01(c.B * 0.6))
end

local function shortestArcDelta(target: number, current: number): number
	local d = (target - current) % (math.pi * 2)
	if d > math.pi then d -= math.pi * 2 end
	return d
end

local function yawFromForward(fwd: Vector3): number
	return math.atan2(-fwd.X, -fwd.Z)
end

-- Removes anything in the cloned model whose joints reference parts OUTSIDE
-- the clone, OR whose presence could yank the activator's character. The
-- biggest culprit is KartSeatWeld: a Weld parented to the Seat with Part1 =
-- activator HRP. When Clone() copies the Weld, the external HRP reference
-- is preserved — so without this scrub, the clone instantly welds the
-- driver to itself and the player snaps over.
local function scrubExternalJointsAndSeats(clone: Model)
	local descendantSet: { [Instance]: true } = {}
	for _, d in clone:GetDescendants() do
		descendantSet[d] = true
	end
	descendantSet[clone] = true

	for _, d in clone:GetDescendants() do
		if d:IsA("JointInstance") then
			local p0 = (d :: any).Part0
			local p1 = (d :: any).Part1
			if (p0 and not descendantSet[p0]) or (p1 and not descendantSet[p1]) then
				d:Destroy()
			end
		elseif d:IsA("Humanoid") then
			-- Defensive: a Humanoid inside the cloned model would try to
			-- interact with seats; we never want that on a decoy.
			d:Destroy()
		elseif d:IsA("Seat") then
			-- Keep the seat as visual geometry but disable its magnet
			-- behavior so it can't grab any nearby humanoid.
			d.Disabled = true
		elseif d:IsA("VehicleSeat") then
			d.Disabled = true
		end
	end
end

return {
	Id = "CloneCar",
	Name = "Clone Car",
	Icon = "👥",
	Description = "Spawns a decoy kart that drives around you on its own.",
	Cooldown = 14.0,
	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?)
		local activator = findKartByOwner(ownerId)
		if not activator then return end
		local activatorBody = activator:FindFirstChild("Body")
		if not activatorBody or not activatorBody:IsA("BasePart") then return end

		local clonesFolder = workspace:FindFirstChild("AbilityClones")
		if not clonesFolder then
			clonesFolder = Instance.new("Folder")
			clonesFolder.Name = "AbilityClones"
			clonesFolder.Parent = workspace
		end

		local clone = activator:Clone()
		clone.Name = activator.Name .. "_Clone"
		clone:SetAttribute("OwnerUserId", nil)
		clone:SetAttribute("IsAbilityClone", true)

		-- Strip references to the activator's character before any property
		-- writes — must happen before reparenting so no one-frame yank.
		scrubExternalJointsAndSeats(clone)

		local cloneBody = clone:FindFirstChild("Body")
		if not cloneBody or not cloneBody:IsA("BasePart") then
			clone:Destroy()
			return
		end

		-- Pick a side: random initial lane.
		local side = if math.random() < 0.5 then -1 else 1

		local actRight0 = Vector3.new(activatorBody.CFrame.RightVector.X, 0, activatorBody.CFrame.RightVector.Z)
		actRight0 = if actRight0.Magnitude < 1e-3 then Vector3.new(1, 0, 0) else actRight0.Unit
		local actFwd0 = Vector3.new(activatorBody.CFrame.LookVector.X, 0, activatorBody.CFrame.LookVector.Z)
		actFwd0 = if actFwd0.Magnitude < 1e-3 then Vector3.new(0, 0, -1) else actFwd0.Unit

		local spawnPos = activatorBody.Position
			+ actRight0 * side * CRUISE_OFFSET_MIN
			+ actFwd0 * CRUISE_LEAD
		spawnPos = Vector3.new(spawnPos.X, activatorBody.Position.Y, spawnPos.Z)

		cloneBody.CFrame = CFrame.lookAt(spawnPos, spawnPos + actFwd0)

		for _, d in clone:GetDescendants() do
			if d:IsA("BasePart") then
				tintPart(d)
				d.CanCollide = false
				d.CanQuery = false
				d.CanTouch = false
			end
		end

		clone.Parent = clonesFolder

		-- Optional cosmetic skin: additive only. We don't replace existing
		-- decoy parts (that breaks the kinematic Body reference) — we just
		-- attach the skin model to the clone's body via WeldConstraint.
		local skin = Assets.get("CloneCar", "Models/DecoySkin")
		if skin then
			if skin:IsA("Model") then
				skin:PivotTo(cloneBody.CFrame)
				for _, d in skin:GetDescendants() do
					if d:IsA("BasePart") then
						d.Anchored = false
						d.CanCollide = false
						d.CanQuery = false
						d.CanTouch = false
						local weld = Instance.new("WeldConstraint")
						weld.Part0 = cloneBody
						weld.Part1 = d
						weld.Parent = d
					end
				end
				skin.Parent = clone
			elseif skin:IsA("BasePart") then
				skin.Anchored = false
				skin.CanCollide = false
				skin.CanQuery = false
				skin.CanTouch = false
				skin.CFrame = cloneBody.CFrame
				local weld = Instance.new("WeldConstraint")
				weld.Part0 = cloneBody
				weld.Part1 = skin
				weld.Parent = skin
				skin.Parent = clone
			else
				skin.Parent = clone
			end
		end

		-- Spawn-in VFX: asset clone first, procedural fallback otherwise.
		if not Assets.spawnVFX("CloneCar", "Spawn", workspace, cloneBody.CFrame, 0.6) then
			local aura = Instance.new("Part")
			aura.Shape = Enum.PartType.Ball
			aura.Size = Vector3.new(1, 1, 1)
			aura.Material = Enum.Material.Neon
			aura.Color = Color3.fromRGB(255, 150, 40)
			aura.Anchored = true
			aura.CanCollide = false
			aura.CanQuery = false
			aura.CanTouch = false
			aura.Transparency = 0
			aura.CFrame = cloneBody.CFrame
			aura.Parent = workspace
			TweenService:Create(aura, TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
				Size = Vector3.new(8, 8, 8),
				Transparency = 1,
			}):Play()
			Debris:AddItem(aura, 0.25)
			VFX.burstRing(cloneBody.Position, ECHO_COLOR, 1, 7, 0.35)
		end
		Assets.playSound("CloneCar", "Spawn", cloneBody, 0.6)

		-- Sustained echo trail riding the clone body.
		local echoHolder: Instance? = nil
		local echoClone = Assets.get("CloneCar", "VFX/Echo")
		if echoClone then
			if echoClone:IsA("Attachment") then
				echoClone.Parent = cloneBody
			elseif echoClone:IsA("BasePart") then
				echoClone.Anchored = false
				echoClone.CanCollide = false
				echoClone.CanQuery = false
				echoClone.CanTouch = false
				echoClone.CFrame = cloneBody.CFrame
				local weld = Instance.new("WeldConstraint")
				weld.Part0 = cloneBody
				weld.Part1 = echoClone
				weld.Parent = echoClone
				echoClone.Parent = workspace
			else
				echoClone.Parent = cloneBody
			end
			echoHolder = echoClone
		else
			echoHolder = makeEchoAttachment(cloneBody)
		end

		-- ── Kinematic state ─────────────────────────────────────────────
		local pos = spawnPos
		local yaw = yawFromForward(actFwd0)
		local speed = 0
		local waypoint = spawnPos
		local waypointSpeed = 60
		local lastWaypointPick = 0

		-- ── Behavior FSM ────────────────────────────────────────────────
		-- States: "Cruise", "Sprint", "Tail", "Joust"
		-- Each state biases how the waypoint is chosen and how aggressive
		-- the target speed is. Transitions on a timer + occasional
		-- triggered swap (e.g. close to activator → start a Joust).
		local state = "Cruise"
		local stateUntil = os.clock() + 1.5 + math.random() * 1.2

		local function rollNextState(): (string, number)
			-- Weighted random — cruise dominates so the clone is mostly
			-- a believable lane-mate, but the spikes are what sell it.
			local r = math.random()
			if r < 0.55 then return "Cruise", 1.8 + math.random() * 1.5
			elseif r < 0.78 then return "Sprint", 1.2 + math.random() * 0.8
			elseif r < 0.92 then return "Tail",   1.4 + math.random() * 1.0
			else                  return "Joust",  0.8 + math.random() * 0.4 end
		end

		local function pickWaypoint(actPos: Vector3, actFwd: Vector3, actRight: Vector3, actSpeed: number): (Vector3, number)
			-- Returns: (waypoint world position, desired forward speed)
			-- Anchor the waypoint to where the activator IS RIGHT NOW so the
			-- clone is always reacting to live position, not a stale snapshot.
			if state == "Cruise" then
				local lateral = CRUISE_OFFSET_MIN + math.random() * (CRUISE_OFFSET_MAX - CRUISE_OFFSET_MIN)
				local lead = CRUISE_LEAD + math.random() * 6
				local p = actPos + actRight * side * lateral + actFwd * lead
				return Vector3.new(p.X, actPos.Y, p.Z), math.max(actSpeed * 1.0, 70)
			elseif state == "Sprint" then
				local lateral = (math.random() - 0.5) * 18
				local p = actPos + actRight * lateral + actFwd * (SPRINT_LEAD + math.random() * 10)
				return Vector3.new(p.X, actPos.Y, p.Z), TOP_SPEED
			elseif state == "Tail" then
				local lateral = side * (CRUISE_OFFSET_MIN + math.random() * 8)
				local p = actPos + actRight * lateral + actFwd * (TAIL_TRAIL - math.random() * 8)
				return Vector3.new(p.X, actPos.Y, p.Z), math.max(actSpeed * 0.9, 55)
			else -- Joust: aim across the activator's nose, then peel
				local p = actPos + actRight * (-side) * 4 + actFwd * JOUST_OVERSHOOT
				return Vector3.new(p.X, actPos.Y, p.Z), TOP_SPEED
			end
		end

		-- Exhaust puffs from a rear emitter point so the decoy looks alive.
		local lastPuff = 0
		local function emitPuff()
			local puff = Instance.new("Part")
			puff.Shape = Enum.PartType.Ball
			puff.Size = Vector3.new(1.2, 1.2, 1.2)
			puff.Material = Enum.Material.Neon
			puff.Color = Color3.fromRGB(255, 180, 80)
			puff.Anchored = true
			puff.CanCollide = false
			puff.CanQuery = false
			puff.CanTouch = false
			puff.Transparency = 0.35
			local back = cloneBody.CFrame * CFrame.new(0, 0.2, 3.5)
			puff.CFrame = back
			puff.Parent = workspace
			TweenService:Create(puff, TweenInfo.new(0.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
				Size = Vector3.new(3, 3, 3),
				Transparency = 1,
			}):Play()
			Debris:AddItem(puff, 0.45)
		end

		local alive = true
		local conn: RBXScriptConnection? = nil
		conn = RunService.Heartbeat:Connect(function(dt)
			if not alive then return end
			if not activatorBody.Parent or not cloneBody.Parent then
				alive = false
				if conn then conn:Disconnect() end
				return
			end

			-- State transitions
			local now = os.clock()
			if now >= stateUntil then
				state, stateUntil = rollNextState()
				stateUntil = now + stateUntil
				-- Flip lane often when entering Cruise / Tail so the clone
				-- doesn't camp the same side forever.
				if state == "Cruise" or state == "Tail" then
					if math.random() < 0.6 then side = -side end
				end
				lastWaypointPick = 0 -- force a fresh waypoint immediately
			end

			-- Activator basis
			local actRight = Vector3.new(activatorBody.CFrame.RightVector.X, 0, activatorBody.CFrame.RightVector.Z)
			actRight = if actRight.Magnitude < 1e-3 then Vector3.new(1, 0, 0) else actRight.Unit
			local actFwd = Vector3.new(activatorBody.CFrame.LookVector.X, 0, activatorBody.CFrame.LookVector.Z)
			actFwd = if actFwd.Magnitude < 1e-3 then Vector3.new(0, 0, -1) else actFwd.Unit
			local actVel = activatorBody.AssemblyLinearVelocity
			local actSpeed = Vector3.new(actVel.X, 0, actVel.Z).Magnitude

			-- Re-pick waypoint when reached, when stale, or when state changed
			local flatToWp = Vector3.new(waypoint.X - pos.X, 0, waypoint.Z - pos.Z)
			if flatToWp.Magnitude < WAYPOINT_REACHED or (now - lastWaypointPick) > 1.0 then
				local wp, desired = pickWaypoint(activatorBody.Position, actFwd, actRight, actSpeed)
				waypoint = wp
				waypointSpeed = desired
				lastWaypointPick = now
			end

			-- Desired speed eases off near the waypoint so the clone doesn't shoot past
			local toWp = Vector3.new(waypoint.X - pos.X, 0, waypoint.Z - pos.Z)
			local toWpDist = toWp.Magnitude
			local desiredSpeed = waypointSpeed
			if toWpDist < 12 then
				desiredSpeed = math.max(desiredSpeed * 0.6, 40)
			end

			-- Steer: rotate yaw toward direction of waypoint, capped by MAX_TURN_RATE
			if toWpDist > 1e-3 then
				local desiredYaw = math.atan2(-toWp.Unit.X, -toWp.Unit.Z)
				local delta = shortestArcDelta(desiredYaw, yaw)
				local maxStep = MAX_TURN_RATE * dt
				if delta > maxStep then delta = maxStep
				elseif delta < -maxStep then delta = -maxStep end
				yaw += delta
			end

			-- Throttle: accel/decel toward desired speed
			if speed < desiredSpeed then
				speed = math.min(desiredSpeed, speed + ACCEL * dt)
			else
				speed = math.max(desiredSpeed, speed - DECEL * dt)
			end

			-- Integrate position along current heading
			local heading = Vector3.new(-math.sin(yaw), 0, -math.cos(yaw))
			pos = pos + heading * (speed * dt)
			-- Keep clone planar at activator's Y so it stays on-road
			pos = Vector3.new(pos.X, activatorBody.Position.Y, pos.Z)

			cloneBody.CFrame = CFrame.new(pos) * CFrame.fromOrientation(0, yaw, 0)

			-- Exhaust puff cadence scales with speed; never below 0.18s apart
			local puffGap = math.max(0.12, 0.5 - speed / 400)
			if now - lastPuff > puffGap then
				emitPuff()
				lastPuff = now
			end
		end)

		-- ── Spinout exit ─────────────────────────────────────────────────
		-- Instead of just fading, the clone spins in place for ~0.5s then
		-- pops. Reads like the decoy "wiped out" — much more fun than a
		-- silent transparency tween.
		task.delay(LIFETIME, function()
			alive = false
			if conn then conn:Disconnect() end
			if not clone.Parent then return end

			local spinStart = os.clock()
			local spinDuration = 0.55
			local spinSpeed = math.rad(720) * (if math.random() < 0.5 then -1 else 1)
			local startYaw = yaw
			local startPos = pos

			local spinConn: RBXScriptConnection? = nil
			spinConn = RunService.Heartbeat:Connect(function(_dt)
				if not cloneBody.Parent then
					if spinConn then spinConn:Disconnect() end
					return
				end
				local t = os.clock() - spinStart
				if t >= spinDuration then
					if spinConn then spinConn:Disconnect() end
					return
				end
				local frac = t / spinDuration
				local curYaw = startYaw + spinSpeed * t * (1 - frac * 0.5)
				cloneBody.CFrame = CFrame.new(startPos) * CFrame.fromOrientation(0, curYaw, 0)
			end)

			-- Despawn VFX: prefer authored asset, otherwise the procedural
			-- skid-burst + ring combo.
			if not Assets.spawnVFX("CloneCar", "Despawn", workspace, cloneBody.CFrame, 0.8) then
				local burst = Instance.new("Part")
				burst.Shape = Enum.PartType.Ball
				burst.Size = Vector3.new(2, 2, 2)
				burst.Material = Enum.Material.Neon
				burst.Color = Color3.fromRGB(255, 200, 100)
				burst.Anchored = true
				burst.CanCollide = false
				burst.CanQuery = false
				burst.CanTouch = false
				burst.Transparency = 0.2
				burst.CFrame = cloneBody.CFrame
				burst.Parent = workspace
				TweenService:Create(burst, TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
					Size = Vector3.new(10, 10, 10),
					Transparency = 1,
				}):Play()
				Debris:AddItem(burst, 0.55)
				VFX.burstRing(cloneBody.Position, ECHO_COLOR, 1, 9, 0.5)
			end
			Assets.playSound("CloneCar", "Despawn", cloneBody, 0.6)

			-- Stop the echo trail so leftover particles can finish their
			-- lifetime naturally instead of popping with the clone.
			if echoHolder and echoHolder.Parent then
				for _, d in echoHolder:GetDescendants() do
					if d:IsA("ParticleEmitter") then d.Enabled = false end
				end
				Debris:AddItem(echoHolder, 1)
			end

			local fade = TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
			for _, d in clone:GetDescendants() do
				if d:IsA("BasePart") then
					TweenService:Create(d, fade, { Transparency = 1 }):Play()
				end
			end
			Debris:AddItem(clone, 0.6)
		end)
	end,
}
