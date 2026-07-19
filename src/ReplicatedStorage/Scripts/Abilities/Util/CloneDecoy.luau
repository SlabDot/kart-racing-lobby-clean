--!strict
local Debris = game:GetService("Debris")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local Players = game:GetService("Players")

local Assets = require(script.Parent:WaitForChild("Assets"))
local Runtime = require(script.Parent:WaitForChild("Runtime"))
local Karts = require(script.Parent:WaitForChild("Karts"))
local MatchScene = require(script.Parent.Parent.Parent:WaitForChild("MatchScene"))
local Scope = require(script.Parent:WaitForChild("Scope"))

-- Reuse the real kart's ground sampling so the decoy rides slopes like a live kart
-- (same 4-wheel probe) instead of copying the player's Y and clipping through.
local KartShared = script.Parent.Parent.Parent:WaitForChild("Kart")
local SurfaceFollow = require(KartShared:WaitForChild("Sim"):WaitForChild("Surface"):WaitForChild("SurfaceFollow"))
local KartConfigs = require(KartShared:WaitForChild("Config"):WaitForChild("KartConfigs"))
local MathUtil = require(KartShared:WaitForChild("Util"):WaitForChild("MathUtil"))

local LIFETIME = 10
-- How long the activator's kart can be missing (respawn swap, momentary stream-out) before the decoy
-- gives up. Under this, it holds its last pose and re-attaches when the kart comes back.
local MISSING_GRACE = 2.0

local CloneDecoy = {}


-- Steady follower (no weld): tracks a fixed offset behind + to one side of the
-- activator, matching its heading and easing toward it so it holds formation.
local FOLLOW_DISTANCE = 16      -- studs directly behind the activator
local LANE_OFFSET = 7           -- studs to the side so it doesn't clip the player
local POS_SMOOTH = 9            -- position ease responsiveness (higher = snappier)
local YAW_SMOOTH = 9            -- heading ease responsiveness

-- The decoy's ground/slope probe is a full 4-wheel SurfaceFollow raycast; running it every frame for
-- both decoys was the bulk of this ability's cost. Sample at this rate and hold between samples — the
-- per-frame pos:Lerp smooths the stepped Y, and ChassisTilt springs the stepped normal, so 15 Hz is
-- visually identical to 60 while doing a quarter of the raycasts.
local GROUND_SAMPLE_INTERVAL = 1 / 15

-- SurfaceFollow.sample uses its own yaw convention for the 4 wheel probes; convert
-- the decoy's yaw so the wheel box is oriented correctly on slopes.
local function cloneYawToSurfaceYaw(fwd: Vector3): number
	return math.atan2(fwd.Z, -fwd.X)
end

local function clamp01(v: number): number
	if v < 0 then return 0 end
	if v > 1 then return 1 end
	return v
end

local function shortestArcDelta(target: number, current: number): number
	local d = (target - current) % (math.pi * 2)
	if d > math.pi then d -= math.pi * 2 end
	return d
end

-- Unique RenderStep bind names per spawned decoy.
local nextCloneBindId = 0

-- Active decoys per owner (set of teardown fns), so a re-cast can enforce the one-pair cap
-- instead of stacking decoys forever — the bug behind bots piling them up (they cast on a timer
-- while the previous pair is still alive). Client-local: each viewer tracks its own clones.
local activeByOwner: { [number]: { [() -> ()]: boolean } } = {}

-- Per-owner cast generation. Each cast bumps it; every live decoy checks it each frame and tears
-- itself down the instant a newer cast exists. This caps an owner at the LATEST pair even when a
-- decoy is still mid-spawn during a rapid re-cast (registration in activeByOwner can lag a frame),
-- so spamming always replaces the old pair instead of stacking extra clones.
local genByOwner: { [number]: number } = {}

-- Fire every ParticleEmitter under `root` once, honoring its authored @EmitCount
-- (the particle-kit convention — the Spawn/Despawn rigs ship as Enabled=false burst
-- emitters, so parenting them isn't enough; each one needs a kick). Matches
-- RocketLauncher.burstEmitters. No-op on nil.
local function burstEmitters(root: Instance?)
	if not root then return end
	local function fire(d: Instance)
		if d:IsA("ParticleEmitter") then
			local n = d:GetAttribute("EmitCount")
			d:Emit(if typeof(n) == "number" and n > 0 then n else 12)
		end
	end
	fire(root)
	for _, d in root:GetDescendants() do
		fire(d)
	end
end

-- Roblox can't run a ParticleEmitter backwards, so we fake the "play the spawn in
-- reverse" read for the despawn: per emitter, flip the Size envelope end-to-start
-- (particles SHRINK away instead of growing in) and negate Speed + Acceleration
-- (they pull INWARD / implode instead of bursting out). Transparency is left as-is
-- so they still fade OUT — net effect is the spawn pop run back-to-front: a vanish.
local function reverseEmitter(pe: ParticleEmitter)
	local kps = pe.Size.Keypoints
	local flipped: { NumberSequenceKeypoint } = {}
	for i = #kps, 1, -1 do
		local kp = kps[i]
		table.insert(flipped, NumberSequenceKeypoint.new(1 - kp.Time, kp.Value, kp.Envelope))
	end
	pe.Size = NumberSequence.new(flipped)
	pe.Speed = NumberRange.new(-pe.Speed.Max, -pe.Speed.Min)
	pe.Acceleration = -pe.Acceleration
end

local function reverseAllEmitters(root: Instance?)
	if not root then return end
	if root:IsA("ParticleEmitter") then reverseEmitter(root) end
	for _, d in root:GetDescendants() do
		if d:IsA("ParticleEmitter") then reverseEmitter(d) end
	end
end

-- Play the authored CloneCar VFX (a bare Attachment at VFX/CloneCar) at `cframe`
-- — the kart's middle. A bare Attachment can't position its emitters when parented
-- to workspace, so host it on a tiny invisible anchored part centred on the kart;
-- the host also outlives the (about-to-despawn) clone so the burst isn't cut short.
-- `reverse` flips each emitter into an implosion (the spawn pop run backwards).
local function playCloneVfx(cframe: CFrame, lifetime: number, reverse: boolean, skinId: string?, parent: Instance)
	local vfx = Assets.get("CloneCar", "VFX/CloneCar", skinId)
	if not vfx then return end
	local host = Instance.new("Part")
	host.Name = "_CloneVfxHost"
	host.Transparency = 1
	host.Size = Vector3.one
	host.Anchored = true
	host.CanCollide = false
	host.CanQuery = false
	host.CanTouch = false
	host.CFrame = cframe
	host.Parent = parent
	if vfx:IsA("Attachment") then
		vfx.CFrame = CFrame.new() -- centred on the host = the kart's middle
		vfx.Parent = host
	elseif vfx:IsA("BasePart") then
		vfx.CFrame = cframe
		vfx.Anchored = true
		vfx.CanCollide = false
		vfx.CanQuery = false
		vfx.CanTouch = false
		vfx.Parent = host
	else
		vfx.Parent = host
	end
	if reverse then reverseAllEmitters(vfx) end
	burstEmitters(vfx)
	Debris:AddItem(host, lifetime)
end

-- ChassisTilt / WheelAnimator live in the LocalPlayer's controller scripts (client
-- only), but this module is also required on the server, so resolve them lazily on
-- the client inside OnActivated — never at module load. Cached after first success.
local renderModules: any = nil
local function getRenderModules(): any
	if renderModules then return renderModules end
	if not RunService:IsClient() then return nil end
	local ok, mods = pcall(function()
		local kc = Players.LocalPlayer
			:WaitForChild("PlayerScripts", 5)
			:WaitForChild("Controllers", 5)
			:WaitForChild("KartController", 5)
		-- Recursive find, NOT WaitForChild on a flat name: these live under KartController/Animation
		-- (and Tick under Kart/Sim). The old direct-child WaitForChild(...,5) missed them and yielded a
		-- full 5s every cast — the decoy sat frozen until it timed out, then the follow bind finally ran
		-- (the "spawns, stays, then snaps into place" delay + the window that let re-casts stack karts).
		local tilt = kc:FindFirstChild("ChassisTilt", true)
		local wheels = kc:FindFirstChild("WheelAnimator", true)
		local tick = KartShared:FindFirstChild("Tick", true)
		if not (tilt and wheels and tick) then
			error("clone render modules missing")
		end
		return {
			Tilt = require(tilt),
			Wheels = require(wheels),
			Tick = require(tick),
		}
	end)
	if ok then renderModules = mods end
	return renderModules
end

-- Matches DriverMount.SEAT_OFFSET (HRP rides 1.5 studs above the seat, seat-local).
local DRIVER_SEAT_OFFSET = Vector3.new(0, 1.5, 0)

-- Clone the activator's character and weld it into the decoy's seat so the decoy has a driver. Scripts +
-- Animator are stripped and the captured sit pose baked into C0 to freeze it; the Humanoid is KEPT (and
-- frozen) so the driver's clothing still renders.
local function mountDriver(clone: Model, ownerId: number)
	local plr = Players:GetPlayerByUserId(ownerId)
	local char = plr and plr.Character
	if not char then return end
	local seat = clone:FindFirstChildWhichIsA("Seat", true)
		or clone:FindFirstChildWhichIsA("VehicleSeat", true)
	if not seat then return end

	-- Characters are often non-Archivable, which makes :Clone() return nil. Force it, then restore.
	local wasArchivable = char.Archivable
	char.Archivable = true
	local driver = char:Clone()
	char.Archivable = wasArchivable
	if not driver then return end
	driver.Name = "CloneDriver"

	-- Capture the live SIT pose: Clone() drops the animated Motor6D.Transform, so
	-- without this the rig snaps to the default standing bind pose. Keyed by part|joint.
	local poseByKey: { [string]: CFrame } = {}
	for _, m in char:GetDescendants() do
		if m:IsA("Motor6D") and m.Parent then
			poseByKey[m.Parent.Name .. "|" .. m.Name] = m.Transform
		end
	end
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
			-- KEEP the Humanoid — classic Shirt/Pants only composite onto the body while one is present, so
			-- destroying it left the decoy driver naked. Freeze it into an inert mannequin instead: no state
			-- machine or balancing forces (it's rigidly welded to the seat), and no overhead nametag. The
			-- Animator is dropped below so nothing animates the captured sit pose back to the bind pose.
			local hum = d :: Humanoid
			hum.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
			hum.EvaluateStateMachine = false
			hum.PlatformStand = true
			hum.AutoRotate = false
		elseif d:IsA("Animator") then
			-- No Animator = the re-applied Motor6D sit pose sticks (nothing overwrites Transform each frame).
			d:Destroy()
		elseif d:IsA("LuaSourceContainer") then
			d:Destroy()
		end
	end

	-- Re-apply the captured sit pose. BAKE it into the static C0 (not Transform): Motor6D world pose is
	-- Part0 * C0 * Transform * C1^-1, so folding the captured Transform into C0 and zeroing Transform is
	-- visually identical — but survives even if Roblox auto-recreates an Animator under the kept Humanoid
	-- (an Animator only ever resets Transform, never C0), so the driver can't snap back to the bind pose.
	for _, m in driver:GetDescendants() do
		if m:IsA("Motor6D") and m.Parent then
			local t = poseByKey[m.Parent.Name .. "|" .. m.Name]
			if t then
				m.C0 = m.C0 * t
				m.Transform = CFrame.identity
			end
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

-- Remove any cloned joint that references parts OUTSIDE the clone. Key culprit:
-- KartSeatWeld (Part1 = activator HRP) survives Clone() and would snap the player
-- onto the decoy. Must run BEFORE reparenting.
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
			-- A Humanoid inside the clone would interact with seats; never on a decoy.
			d:Destroy()
		elseif d:IsA("Seat") then
			-- Keep the seat as geometry but disable its magnet so it can't grab a humanoid.
			d.Disabled = true
		elseif d:IsA("VehicleSeat") then
			d.Disabled = true
		end
	end
end

-- Build ONE decoy on `side` (-1 = left, +1 = right). CloneCar spawns two (one each). `gen` is the
-- owner's cast generation at spawn time — the decoy self-destructs once genByOwner[ownerId] moves past it.
local function spawnDecoy(ownerId: number, kartModel: Model?, side: number, gen: number)
		local activator = kartModel or Karts.findByOwner(ownerId)
		if not activator then return end
		local activatorBody = Karts.getBody(activator)
		if not activatorBody then return end

		-- Per-kart cosmetic skin slot; nil = default look.
		local skinId = Karts.getSkin(activator, "CloneCar")

		-- Group the decoy + its burst in the CASTER's match scene (Props/VFX), not a flat workspace
		-- folder: keeps matches physically separated and lets destroyScene() sweep leftover decoys at
		-- match end. The decoy is client-local (OnActivated only runs on same-layer viewers), so it
		-- needs no extra layer hiding — but tag MatchId for consistency. Props (not Karts) so it isn't
		-- pulled into KartController / the kart-vs-kart contact resolver.
		local matchId = activator:GetAttribute("MatchId")
		local layerId = if typeof(matchId) == "string" then matchId else ""
		local sceneVfx: Instance = MatchScene.subFolder(layerId, "VFX") or MatchScene.localVfxParent()
		-- Props of the decoy's own scene; localPropsParent() falls back to the viewer scene → Lobby
		-- Props → a named loose folder, never a persistent workspace-root folder destroyScene can't reach.
		local clonesFolder: Instance = MatchScene.subFolder(layerId, "Props") or MatchScene.localPropsParent()

		local clone = activator:Clone()
		clone.Name = activator.Name .. "_Clone"
		clone:SetAttribute("OwnerUserId", nil)
		clone:SetAttribute("IsAbilityClone", true)
		clone:SetAttribute("MatchId", layerId)

		-- Strip references to the activator's character before any property writes.
		scrubExternalJointsAndSeats(clone)

		local cloneBody = clone:FindFirstChild("Body")
		if not cloneBody or not cloneBody:IsA("BasePart") then
			clone:Destroy()
			return
		end
		-- PivotTo / GetPivot key off PrimaryPart; ensure it's the Body.
		clone.PrimaryPart = cloneBody

		-- A cloaked activator's decoy should read as cloaked too: match the activator's per-viewer
		-- fade (faint for the caster, invisible for opponents) so a ghost driver never sits on a solid
		-- kart. When NOT cloaked, restore any inherited fade so the decoy is fully visible. Either way
		-- the cloak *attrs* never ride on a decoy — targeting + the fade tracker key off the real kart.
		local cloaked = Karts.isCloaked(activator)
		local cloakTarget = if cloaked then activatorBody.Transparency else 0
		clone:SetAttribute("Effect_Cloak_Until", nil)
		clone:SetAttribute("Invisibility_Token", nil)
		for _, d in clone:GetDescendants() do
			local origT = d:GetAttribute("Invisibility_Orig")
			if typeof(origT) == "number" then
				if not cloaked then
					(d :: any).Transparency = origT
				end
				d:SetAttribute("Invisibility_Orig", nil)
			end
		end

		-- Resolve this kart's stats (half-extents, RestingYOffset, probe length) to
		-- drive the shared SurfaceFollow probe. Unknown id → nil, fall back to copying Y.
		local kartId = activator:GetAttribute("KartId")
		local stats: any = nil
		if typeof(kartId) == "string" then
			local ok, resolved = pcall(KartConfigs.resolveForModel, kartId, clone)
			if ok then stats = resolved end
		end

		-- Ground-probe params: exclude this clone, every real kart, and every other
		-- decoy so the downward ray only lands on the track.
		local groundRcParams = RaycastParams.new()
		groundRcParams.FilterType = Enum.RaycastFilterType.Exclude
		groundRcParams.IgnoreWater = false
		local function rebuildGroundFilter()
			local exclude: { Instance } = { clone }
			-- The scene root holds every kart across all matches, so one entry excludes them all.
			local sceneRoot = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
			if sceneRoot then
				table.insert(exclude, sceneRoot)
			end
			for _, c in clonesFolder:GetChildren() do
				if c ~= clone then
					table.insert(exclude, c)
				end
			end
			groundRcParams.FilterDescendantsInstances = exclude
		end
		rebuildGroundFilter()

		-- Resting Y + slope normal at a planar position via the shared 4-wheel probe.
		-- velocity = 0 disables look-ahead so we sample exactly under the decoy.
		-- Returns nil Y when airborne; the normal feeds ChassisTilt.
		local function sampleGround(planarPos: Vector3, surfYaw: number): (number?, Vector3?)
			if not stats then return nil, nil end
			local surf = SurfaceFollow.sample(planarPos, surfYaw, 0, 0, stats, groundRcParams)
			if surf.groundY then
				local nY = if surf.groundNormal then surf.groundNormal.Y else 1
				return surf.groundY + MathUtil.slopeRideOffset(stats.RestingYOffset, nY), surf.groundNormal
			end
			return nil, nil
		end

		-- `side` (−1 left / +1 right) is passed in — one decoy per side.

		-- Kart visual forward is the Body's local -X (-RightVector), NOT LookVector;
		-- LookVector is the lateral lane axis. Getting this wrong rotates the decoy 90.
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

		-- Face forward like a real kart (Body's local -X), posed as RemoteKartView does
		-- so ChassisTilt agrees.
		cloneBody.CFrame = CFrame.new(spawnPos) * CFrame.fromOrientation(0, spawnYaw, 0)

		for _, d in clone:GetDescendants() do
			if d:IsA("BasePart") then
				d.CanCollide = false
				d.CanQuery = false
				d.CanTouch = false
				-- Force the non-colliding kart group in case a cloned part carried a
				-- colliding group over, so the decoy can never push players around.
				pcall(function()
					d.CollisionGroup = "KartGhost"
				end)
			elseif d:IsA("ParticleEmitter") or d:IsA("Trail") or d:IsA("Beam")
				or d:IsA("Smoke") or d:IsA("Fire") or d:IsA("Sparkles") then
				-- Strip any cosmetic VFX that rode along on the cloned kart (boost flames,
				-- drift trails, etc. attached at runtime to the live kart). The decoy's
				-- only VFX is the authored CloneCar spawn/despawn burst.
				d:Destroy()
			end
		end

		clone.Parent = clonesFolder

		-- Put a copy of the activator's driver in the seat so the decoy reads as a racer. Best-effort:
		-- a driver/skin failure must never abort spawnDecoy before the follow bind + registration below,
		-- or the decoy is left frozen AND unregistered (uncleanable by a re-cast — the stacking bug).
		pcall(mountDriver, clone, ownerId)

		-- Optional cosmetic skin: additive only (replacing parts breaks the kinematic
		-- Body reference) — weld the skin model to the clone's body.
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

		-- The mounted driver (cloned from the faded character) and any welded skin come in AFTER the
		-- inherited-fade pass above, so fade them to the caster's cloak level here to keep the whole
		-- decoy uniformly cloaked. No-op when not cloaked (cloakTarget = 0, math.max preserves).
		if cloaked then
			for _, d in clone:GetDescendants() do
				if d:IsA("BasePart") or d:IsA("Decal") or d:IsA("Texture") then
					(d :: any).Transparency = math.max((d :: any).Transparency, cloakTarget)
				end
			end
		end

		-- Spawn-in: authored burst at the kart's middle + sound. This is the decoy's
		-- ONLY VFX — no echo trail / procedural effects.
		playCloneVfx(cloneBody.CFrame, 1.2, false, skinId, sceneVfx)
		Assets.playSound("CloneCar", "Spawn", cloneBody, 0.6, skinId)

		-- Follower state.
		local pos = spawnPos
		local yaw = spawnYaw -- SurfaceFollow / kart yaw convention
		local lastPos = spawnPos -- for deriving speed (wheel spin)

		-- Reuse the real kart's cosmetic modules (tilt + wheels) by feeding them a live
		-- KartState we mutate each frame. If they can't load, the decoy still follows +
		-- ground-snaps; it just won't tilt or animate wheels.
		local mods = getRenderModules()
		local kartState: any = nil
		local tiltHandle: any = nil
		local wheelHandle: any = nil
		if mods and stats then
			-- Cosmetics are best-effort: if attach() throws for a given kart, it must NOT abort spawnDecoy
			-- before the follow render-step below is bound (that left a frozen decoy that only a re-cast
			-- cleared). On failure the decoy still follows + ground-snaps, just without tilt/wheel spin.
			local ok, err = pcall(function()
				kartState = mods.Tick.initialState(cloneBody.CFrame, yaw)
				local synthInput = { tick = 0, steer = 0, throttle = false, brake = false, drift = false, slow = false }
				wheelHandle = mods.Wheels.attach(clone, kartState, function()
					return synthInput
				end, stats)
				tiltHandle = mods.Tilt.attach(clone, kartState)
			end)
			if not ok then
				warn("[CloneDecoy] cosmetics attach failed (decoy still follows): " .. tostring(err))
			end
		end
		local function stopCosmetics()
			if tiltHandle then tiltHandle.detach() tiltHandle = nil end
			if wheelHandle then wheelHandle.detach() wheelHandle = nil end
		end

		local alive = true
		local renderBindName = "CloneCar_" .. tostring(nextCloneBindId)
		nextCloneBindId += 1

		-- Pose at Camera-2 so ChassisTilt at Camera-1 reads our fresh yaw-only pivot
		-- and layers the slope tilt on top.
		local function stopFollow()
			if not alive then return end
			alive = false
			pcall(function()
				RunService:UnbindFromRenderStep(renderBindName)
			end)
		end

		-- Registry handle: tears the decoy down NOW (used when a re-cast replaces the pair) and
		-- drops it from the owner's active set. Idempotent.
		local teardown: () -> ()
		local function unregister()
			local set = activeByOwner[ownerId]
			if set then
				set[teardown] = nil
				if next(set) == nil then activeByOwner[ownerId] = nil end
			end
		end
		teardown = function()
			stopFollow()
			stopCosmetics()
			unregister()
			if clone.Parent then clone:Destroy() end
		end
		do
			local set = activeByOwner[ownerId]
			if not set then
				set = {}
				activeByOwner[ownerId] = set
			end
			set[teardown] = true
		end

		local missingSince: number? = nil
		-- Throttled ground probe (see GROUND_SAMPLE_INTERVAL). Seed from the spawn snap so the first frames
		-- rest correctly before the first resample.
		local groundAccum = GROUND_SAMPLE_INTERVAL
		local cachedGroundY: number? = spawnGroundY
		local cachedGroundNormal: Vector3? = nil
		RunService:BindToRenderStep(renderBindName, Enum.RenderPriority.Camera.Value - 2, function(dt)
			if not alive then return end
			if not cloneBody.Parent then
				teardown()
				return
			end
			-- A newer cast (re-cast / spam) has superseded this pair: drop it so only the latest 2 live.
			if genByOwner[ownerId] ~= gen then
				teardown()
				return
			end

			-- Re-resolve the activator's CURRENT kart body each frame rather than trusting the cast-time
			-- reference. A respawn / kart-switch swaps in a NEW model (the captured body goes stale, so the
			-- decoy would freeze or tear down — the "sometimes doesn't follow" bug), and StreamingEnabled
			-- can drop a remote kart's body for a beat. Hold the last pose while it's briefly gone; only
			-- give up once it stays gone past the grace window.
			local liveKart = if kartModel and kartModel.Parent then kartModel else Karts.findByOwner(ownerId)
			local activatorBody = Karts.getBody(liveKart)
			if not activatorBody then
				missingSince = missingSince or os.clock()
				if os.clock() - (missingSince :: number) > MISSING_GRACE then
					teardown()
				end
				return
			end
			missingSince = nil

			-- Activator basis (flattened): forward = -RightVector, lateral = LookVector.
			local actCF = activatorBody.CFrame
			local actFwd = Vector3.new(-actCF.RightVector.X, 0, -actCF.RightVector.Z)
			actFwd = if actFwd.Magnitude < 1e-3 then Vector3.new(0, 0, -1) else actFwd.Unit
			local actSide = Vector3.new(actCF.LookVector.X, 0, actCF.LookVector.Z)
			actSide = if actSide.Magnitude < 1e-3 then Vector3.new(1, 0, 0) else actSide.Unit

			-- Fixed formation target behind + to one side of the activator (no leading).
			local target = activatorBody.Position
				- actFwd * FOLLOW_DISTANCE
				+ actSide * side * LANE_OFFSET

			-- Match the activator's heading exactly.
			local targetYaw = cloneYawToSurfaceYaw(actFwd)
			yaw += shortestArcDelta(targetYaw, yaw) * clamp01(YAW_SMOOTH * dt)

			-- Ground check at the decoy's own XZ + heading: rest Y (rides slopes) + slope
			-- normal for ChassisTilt. Throttled — hold the last probe between samples. Fall back to the
			-- player's Y if nothing's under it.
			groundAccum += dt
			if groundAccum >= GROUND_SAMPLE_INTERVAL then
				groundAccum = 0
				cachedGroundY, cachedGroundNormal = sampleGround(target, yaw)
			end
			local groundTargetY, groundNormal = cachedGroundY, cachedGroundNormal
			target = Vector3.new(target.X, groundTargetY or activatorBody.Position.Y, target.Z)

			-- Ease toward the target so it glides into place.
			pos = pos:Lerp(target, clamp01(POS_SMOOTH * dt))

			-- Yaw-only pose; ChassisTilt applies tilt via Body.PivotOffset after.
			clone:PivotTo(CFrame.new(pos) * CFrame.fromOrientation(0, yaw, 0))

			-- Speed from per-frame displacement, for wheel spin.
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

		end)

		-- Spinout exit: the clone spins in place for ~0.5s then pops ("wiped out").
		task.delay(LIFETIME, function()
			stopFollow()
			-- Detach tilt/wheels first: ChassisTilt.detach resets Body.PivotOffset to
			-- identity, so the spin's direct CFrame writes don't fight a leftover offset.
			stopCosmetics()
			unregister() -- a decoy mid-despawn no longer counts toward the owner's pair
			if not clone.Parent then return end

			local spinStart = os.clock()
			local spinDuration = 0.55
			local spinSpeed = math.rad(720) * (if math.random() < 0.5 then -1 else 1)
			local startYaw = yaw
			local startPos = pos

			-- Scope tears down the spin Heartbeat even if the clone is destroyed out from
			-- under us (round end / respawn) before the loop's own checks fire.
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

			-- Despawn = the same burst at the kart's middle, played BACKWARDS (implosion
			-- / vanish): reverse=true flips each emitter so particles shrink + pull inward.
			-- Generous lifetime so the slowest reversed particle finishes after the clone.
			playCloneVfx(cloneBody.CFrame, 1.4, true, skinId, sceneVfx)
			Assets.playSound("CloneCar", "Despawn", cloneBody, 0.6, skinId)

			local fade = TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
			for _, d in clone:GetDescendants() do
				if d:IsA("BasePart") then
					TweenService:Create(d, fade, { Transparency = 1 }):Play()
				end
			end
			Debris:AddItem(clone, 0.6)
		end)
	end

-- CloneCar fires TWO decoys: one flanking each side of the racer. Duplication caps at this one
-- pair — a re-cast (or a bot's timed re-cast) tears down the owner's existing decoys first instead
-- of stacking a new pair on top, so there are never more than 2 alive per owner.
function CloneDecoy.onActivated(ownerId: number, _abilityId: string, kartModel: Model?)
	-- Bump the generation FIRST so any decoy still mid-spawn from a previous cast sees it's superseded
	-- and tears itself down next frame — the cap holds even when activeByOwner registration lags.
	local gen = (genByOwner[ownerId] or 0) + 1
	genByOwner[ownerId] = gen

	local existing = activeByOwner[ownerId]
	if existing then
		local fns: { () -> () } = {}
		for fn in existing do
			table.insert(fns, fn)
		end
		for _, fn in fns do
			fn()
		end
	end
	spawnDecoy(ownerId, kartModel, -1, gen)
	spawnDecoy(ownerId, kartModel, 1, gen)
end

return CloneDecoy
