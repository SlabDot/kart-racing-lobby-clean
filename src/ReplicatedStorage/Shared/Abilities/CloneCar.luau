--!strict
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local Players = game:GetService("Players")

local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))

-- Reuse the real kart's ground sampling so the decoy rides exactly like a
-- live kart (same 4-wheel probe, same resting offset) instead of copying the
-- player's Y and clipping through slopes.
local KartShared = script.Parent.Parent:WaitForChild("Kart")
local SurfaceFollow = require(KartShared:WaitForChild("Surface"):WaitForChild("SurfaceFollow"))
local KartConfigs = require(KartShared:WaitForChild("KartConfigs"))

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

-- Steady follower model. The clone is NOT slaved (no weld), but it tracks a
-- FIXED relative offset behind + to one side of the activator and matches the
-- activator's heading. It eases toward that target each frame so it reads as a
-- calm wingman that holds formation — it never drives ahead, peels off, or
-- spins, which is what was confusing other players.
local FOLLOW_DISTANCE = 16      -- studs directly behind the activator
local LANE_OFFSET = 7           -- studs to the side so it doesn't clip the player
local POS_SMOOTH = 9            -- position ease responsiveness (higher = snappier)
local YAW_SMOOTH = 9            -- heading ease responsiveness

-- SurfaceFollow.sample expects its own yaw convention (forward =
-- <-cos(yaw), 0, sin(yaw)>) for placing the 4 wheel probes; CloneCar tracks
-- yaw as <-sin(yaw), 0, -cos(yaw)>. Convert so the wheel box is oriented
-- correctly under the decoy on slopes.
local function cloneYawToSurfaceYaw(fwd: Vector3): number
	return math.atan2(fwd.Z, -fwd.X)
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

-- Unique RenderStep bind names per spawned decoy.
local nextCloneBindId = 0

-- ChassisTilt / WheelAnimator / Tick are the real kart's cosmetic + state
-- modules. ChassisTilt and WheelAnimator live in the LocalPlayer's controller
-- scripts (client only); CloneCar is ALSO required on the server (AbilityService
-- reads its config), so we must resolve them lazily on the client inside
-- OnActivated — never at module load. Cached after the first success.
local renderModules: any = nil
local function getRenderModules(): any
	if renderModules then return renderModules end
	if not RunService:IsClient() then return nil end
	local ok, mods = pcall(function()
		local kc = Players.LocalPlayer
			:WaitForChild("PlayerScripts", 5)
			:WaitForChild("Controllers", 5)
			:WaitForChild("KartController", 5)
		return {
			Tilt = require(kc:WaitForChild("ChassisTilt", 5)),
			Wheels = require(kc:WaitForChild("WheelAnimator", 5)),
			Tick = require(KartShared:WaitForChild("Tick", 5)),
		}
	end)
	if ok then renderModules = mods end
	return renderModules
end

-- Matches DriverMount.SEAT_OFFSET — the driver's HRP rides 1.5 studs above the
-- seat part, in seat-local space.
local DRIVER_SEAT_OFFSET = Vector3.new(0, 1.5, 0)

-- Clone the activator's character and weld it into the decoy's seat so the
-- decoy visibly has a driver. The character (which replicates to every client)
-- is cloned, stripped of its Humanoid + scripts so it freezes in its current
-- sit pose (the limb Motor6D Transforms are captured at clone time), made
-- non-colliding, and welded HRP→seat with the same offset DriverMount uses.
local function mountDriver(clone: Model, ownerId: number)
	local plr = Players:GetPlayerByUserId(ownerId)
	local char = plr and plr.Character
	if not char then return end
	local seat = clone:FindFirstChildWhichIsA("Seat", true)
		or clone:FindFirstChildWhichIsA("VehicleSeat", true)
	if not seat then return end

	local driver = char:Clone()
	if not driver then return end -- character not Archivable
	driver.Name = "CloneDriver"
	for _, d in driver:GetDescendants() do
		if d:IsA("BasePart") then
			d.Anchored = false
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
			d.Massless = true
			pcall(function()
				d.CollisionGroup = "KartGhost"
			end)
		elseif d:IsA("Humanoid") then
			-- Drop the Humanoid: freezes the sit pose and removes the nametag
			-- so we don't get a duplicate floating name over the decoy.
			d:Destroy()
		elseif d:IsA("LuaSourceContainer") then
			d:Destroy()
		end
	end

	local hrp = driver:FindFirstChild("HumanoidRootPart") :: BasePart?
	if not hrp then
		driver:Destroy()
		return
	end
	hrp.CFrame = seat.CFrame * CFrame.new(DRIVER_SEAT_OFFSET)
	local weld = Instance.new("Weld")
	weld.Name = "CloneSeatWeld"
	weld.Part0 = seat
	weld.Part1 = hrp
	weld.C0 = CFrame.new(DRIVER_SEAT_OFFSET)
	weld.C1 = CFrame.new()
	weld.Parent = seat
	driver.Parent = clone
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
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local activator = kartModel or Karts.findByOwner(ownerId)
		if not activator then return end
		local activatorBody = Karts.getBody(activator)
		if not activatorBody then return end

		-- Per-kart cosmetic skin slot: lets an authored DecoySkin model / spawn
		-- + despawn VFX / sounds override the default look per equipped skin.
		local skinId = Karts.getSkin(activator, "CloneCar")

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
		-- PivotTo / GetPivot (used by ChassisTilt and our pose write) key off
		-- PrimaryPart; ensure it's the Body even if the clone lost it.
		clone.PrimaryPart = cloneBody

		-- If the activator is cloaked (Invisibility), the clone inherits the
		-- faded transparency + cloak attributes and would spawn invisible. A
		-- decoy must be fully visible to fool anyone, so strip all cloak state.
		clone:SetAttribute("Effect_Cloak_Until", nil)
		clone:SetAttribute("Invisibility_Token", nil)
		for _, d in clone:GetDescendants() do
			local origT = d:GetAttribute("Invisibility_Orig")
			if typeof(origT) == "number" then
				(d :: any).Transparency = origT
				d:SetAttribute("Invisibility_Orig", nil)
			end
		end

		-- Resolve this kart's stats from its own bounding box so we can drive
		-- the shared SurfaceFollow probe (half-extents, RestingYOffset, probe
		-- length all come from here). Unknown kart id → leave stats nil and we
		-- fall back to copying the activator's Y.
		local kartId = activator:GetAttribute("KartId")
		local stats: any = nil
		if typeof(kartId) == "string" then
			local ok, resolved = pcall(KartConfigs.resolveForModel, kartId, clone)
			if ok then stats = resolved end
		end

		-- Ground-probe params: exclude this clone, every real kart, and every
		-- other decoy so the downward ray only ever lands on the track — same
		-- precaution RemoteKartView takes for spectated karts.
		local groundRcParams = RaycastParams.new()
		groundRcParams.FilterType = Enum.RaycastFilterType.Exclude
		groundRcParams.IgnoreWater = false
		local function rebuildGroundFilter()
			local exclude: { Instance } = { clone }
			local karts = workspace:FindFirstChild("Karts")
			if karts then
				for _, c in karts:GetChildren() do
					table.insert(exclude, c)
				end
			end
			for _, c in clonesFolder:GetChildren() do
				if c ~= clone then
					table.insert(exclude, c)
				end
			end
			groundRcParams.FilterDescendantsInstances = exclude
		end
		rebuildGroundFilter()

		-- Resting Y + slope normal for the body at a planar position, via the
		-- shared 4-wheel probe. velocity = 0 disables SurfaceFollow's look-ahead
		-- so we sample exactly under the decoy. surfYaw is the decoy's heading
		-- in SurfaceFollow's convention (orients the 4-wheel box). Returns nil Y
		-- when airborne / no hit; the normal feeds ChassisTilt.
		local function sampleGround(planarPos: Vector3, surfYaw: number): (number?, Vector3?)
			if not stats then return nil, nil end
			local surf = SurfaceFollow.sample(planarPos, surfYaw, 0, 0, stats, groundRcParams)
			if surf.groundY then
				return surf.groundY + stats.RestingYOffset, surf.groundNormal
			end
			return nil, nil
		end

		-- Pick a side: random initial lane.
		local side = if math.random() < 0.5 then -1 else 1

		-- Kart visual forward is the Body's local -X (= -RightVector), NOT its
		-- LookVector. The Z axis (LookVector) is the lateral used for the lane
		-- offset. Getting this wrong rotates the decoy 90°.
		local actFwd0 = Vector3.new(-activatorBody.CFrame.RightVector.X, 0, -activatorBody.CFrame.RightVector.Z)
		actFwd0 = if actFwd0.Magnitude < 1e-3 then Vector3.new(0, 0, -1) else actFwd0.Unit
		local actSide0 = Vector3.new(activatorBody.CFrame.LookVector.X, 0, activatorBody.CFrame.LookVector.Z)
		actSide0 = if actSide0.Magnitude < 1e-3 then Vector3.new(1, 0, 0) else actSide0.Unit

		local spawnPos = activatorBody.Position
			- actFwd0 * FOLLOW_DISTANCE
			+ actSide0 * side * LANE_OFFSET
		spawnPos = Vector3.new(spawnPos.X, activatorBody.Position.Y, spawnPos.Z)
		local spawnYaw = cloneYawToSurfaceYaw(actFwd0)
		-- Snap onto the ground at the decoy's own spawn XZ.
		local spawnGroundY = sampleGround(spawnPos, spawnYaw)
		if spawnGroundY then
			spawnPos = Vector3.new(spawnPos.X, spawnGroundY, spawnPos.Z)
		end

		-- Face the same way a real kart does (Body's local -X is forward), posed
		-- exactly how RemoteKartView poses spectated karts so ChassisTilt agrees.
		cloneBody.CFrame = CFrame.new(spawnPos) * CFrame.fromOrientation(0, spawnYaw, 0)

		for _, d in clone:GetDescendants() do
			if d:IsA("BasePart") then
				tintPart(d)
				d.CanCollide = false
				d.CanQuery = false
				d.CanTouch = false
				-- Force the non-colliding kart group too, in case any cloned
				-- part (e.g. an inherited overlap probe) carried a colliding
				-- group over. CanCollide already kills physical contact, but
				-- this guarantees the decoy can never push players around.
				pcall(function()
					d.CollisionGroup = "KartGhost"
				end)
			end
		end

		clone.Parent = clonesFolder

		-- Put a copy of the activator's driver in the seat so the decoy reads
		-- as a real racer, not an empty kart.
		mountDriver(clone, ownerId)

		-- Optional cosmetic skin: additive only. We don't replace existing
		-- decoy parts (that breaks the kinematic Body reference) — we just
		-- attach the skin model to the clone's body via WeldConstraint.
		local skin = Assets.get("CloneCar", "Models/DecoySkin", skinId)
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
		if not Assets.spawnVFX("CloneCar", "Spawn", workspace, cloneBody.CFrame, 0.6, skinId) then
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
		Assets.playSound("CloneCar", "Spawn", cloneBody, 0.6, skinId)

		-- Sustained echo trail riding the clone body.
		local echoHolder: Instance? = nil
		local echoClone = Assets.get("CloneCar", "VFX/Echo", skinId)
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

		-- ── Follower state ──────────────────────────────────────────────
		local pos = spawnPos
		local yaw = spawnYaw -- SurfaceFollow / kart yaw convention
		local lastPos = spawnPos -- for deriving speed (puff cadence + wheel spin)

		-- Reuse the real kart's cosmetic modules so the decoy tilts to slopes
		-- and spins/steers its wheels exactly like a driven kart. They read a
		-- live KartState we mutate each frame — the same contract RemoteKartView
		-- uses for spectated karts. If the modules can't load, the decoy still
		-- follows + ground-snaps; it just won't tilt or animate wheels.
		local mods = getRenderModules()
		local kartState: any = nil
		local tiltHandle: any = nil
		local wheelHandle: any = nil
		if mods and stats then
			kartState = mods.Tick.initialState(cloneBody.CFrame, yaw)
			local synthInput = { tick = 0, steer = 0, throttle = false, brake = false, drift = false, slow = false }
			wheelHandle = mods.Wheels.attach(clone, kartState, function()
				return synthInput
			end, stats)
			tiltHandle = mods.Tilt.attach(clone, kartState)
		end
		local function stopCosmetics()
			if tiltHandle then tiltHandle.detach() tiltHandle = nil end
			if wheelHandle then wheelHandle.detach() wheelHandle = nil end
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
			-- Kart visual forward is local -X, so the rear emitter point is +X.
			local back = cloneBody.CFrame * CFrame.new(3.5, 0.2, 0)
			puff.CFrame = back
			puff.Parent = workspace
			TweenService:Create(puff, TweenInfo.new(0.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
				Size = Vector3.new(3, 3, 3),
				Transparency = 1,
			}):Play()
			Debris:AddItem(puff, 0.45)
		end

		local alive = true
		local renderBindName = "CloneCar_" .. tostring(nextCloneBindId)
		nextCloneBindId += 1

		-- Pose at Camera-2 (just like RemoteKartView) so ChassisTilt at Camera-1
		-- reads our fresh yaw-only pivot and layers the slope tilt on top.
		local function stopFollow()
			if not alive then return end
			alive = false
			pcall(function()
				RunService:UnbindFromRenderStep(renderBindName)
			end)
		end

		RunService:BindToRenderStep(renderBindName, Enum.RenderPriority.Camera.Value - 2, function(dt)
			if not alive then return end
			if not activatorBody.Parent or not cloneBody.Parent then
				stopFollow()
				stopCosmetics()
				return
			end

			local now = os.clock()

			-- Activator basis (flattened). Forward = Body's local -X (-RightVector);
			-- LookVector is the lateral lane axis.
			local actCF = activatorBody.CFrame
			local actFwd = Vector3.new(-actCF.RightVector.X, 0, -actCF.RightVector.Z)
			actFwd = if actFwd.Magnitude < 1e-3 then Vector3.new(0, 0, -1) else actFwd.Unit
			local actSide = Vector3.new(actCF.LookVector.X, 0, actCF.LookVector.Z)
			actSide = if actSide.Magnitude < 1e-3 then Vector3.new(1, 0, 0) else actSide.Unit

			-- Fixed formation target: a constant offset behind + to one side of
			-- the activator. No leading, no lane-swapping — it just holds station.
			local target = activatorBody.Position
				- actFwd * FOLLOW_DISTANCE
				+ actSide * side * LANE_OFFSET

			-- Match the activator's heading exactly (no independent spin/drift).
			local targetYaw = cloneYawToSurfaceYaw(actFwd)
			yaw += shortestArcDelta(targetYaw, yaw) * clamp01(YAW_SMOOTH * dt)

			-- Own ground check at the decoy's own XZ + heading: gives the rest Y
			-- (so it rides slopes instead of sinking) and the slope normal for
			-- ChassisTilt. Fall back to the player's Y if nothing's under it.
			local groundTargetY, groundNormal = sampleGround(target, yaw)
			target = Vector3.new(target.X, groundTargetY or activatorBody.Position.Y, target.Z)

			-- Ease toward the target so it glides into place instead of snapping.
			pos = pos:Lerp(target, clamp01(POS_SMOOTH * dt))

			-- Yaw-only pose; ChassisTilt applies tilt via Body.PivotOffset after.
			clone:PivotTo(CFrame.new(pos) * CFrame.fromOrientation(0, yaw, 0))

			-- Speed from per-frame displacement, for puff cadence + wheel spin.
			local speed = if dt > 1e-4 then (pos - lastPos).Magnitude / dt else 0
			lastPos = pos

			if kartState then
				kartState.position = pos
				kartState.yaw = yaw
				kartState.velocity = speed
				kartState.velDirAngle = yaw
				kartState.lastGroundNormal = groundNormal or Vector3.yAxis
				kartState.onGround = groundTargetY ~= nil
			end

			-- Exhaust puff cadence scales with speed; never below 0.12s apart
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
			stopFollow()
			-- Detach tilt/wheels first: ChassisTilt.detach resets Body.PivotOffset
			-- to identity, so the direct cloneBody.CFrame writes in the spin below
			-- aren't fighting a leftover tilt offset.
			stopCosmetics()
			if not clone.Parent then return end

			local spinStart = os.clock()
			local spinDuration = 0.55
			local spinSpeed = math.rad(720) * (if math.random() < 0.5 then -1 else 1)
			local startYaw = yaw
			local startPos = pos

			-- Scope guarantees the spin Heartbeat is torn down even if the clone
			-- is destroyed out from under us (round end / respawn) before the
			-- loop's own parent check or duration cutoff fires. Cleaned on the
			-- two natural exits below and as a backstop after the spin window.
			local spinScope = Scope.new()
			spinScope:Connect(RunService.Heartbeat, function(_dt)
				if not cloneBody.Parent then
					spinScope:Clean()
					return
				end
				local t = os.clock() - spinStart
				if t >= spinDuration then
					spinScope:Clean()
					return
				end
				local frac = t / spinDuration
				local curYaw = startYaw + spinSpeed * t * (1 - frac * 0.5)
				cloneBody.CFrame = CFrame.new(startPos) * CFrame.fromOrientation(0, curYaw, 0)
			end)
			spinScope:CleanAfter(spinDuration + 0.5)

			-- Despawn VFX: prefer authored asset, otherwise the procedural
			-- skid-burst + ring combo.
			if not Assets.spawnVFX("CloneCar", "Despawn", workspace, cloneBody.CFrame, 0.8, skinId) then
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
			Assets.playSound("CloneCar", "Despawn", cloneBody, 0.6, skinId)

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
