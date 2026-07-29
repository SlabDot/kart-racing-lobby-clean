-- Ground-pound: fling + stun AoE below the caster; mid-air casts dive-bomb. Scales with fall height.
-- A grounded cast first POPS the kart up then slams it back down (the windup); the AoE + impact VFX
-- are delayed to fire at touchdown, not at the button press.
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local ActionFeed = require(script.Parent.Parent:WaitForChild("ActionFeed"))
local MathUtil = require(script.Parent.Parent.Kart:WaitForChild("Util"):WaitForChild("MathUtil"))

local Debris = game:GetService("Debris")

-- Mirror Kart Tuning.Gravity (studs/sec^2) so the leap air-time we schedule the impact around matches
-- what the integrator actually flies. jumpArc's JumpGravityScale does NOT apply here: an ability launch
-- sets onGround=false, so the Integrator skips the takeoff block that sets jumpArc — only our own
-- gravityScale multiplies gravity, making the arc exactly predictable.
local KART_GRAVITY = 175

local CONFIG = {
	DiveSpeed = -160, -- airborne plunge velocity (driver-predicted)
	GroundProbeStuds = 250,
	FullFallStuds = 60, -- fall height at which the stomp hits full power
	MaxPower = 2.6,

	BaseRangeStuds = 18,
	BaseFlingUp = 38,
	BaseFlingOut = 24,
	BaseStunSeconds = 0.5,

	RocksEmitSeconds = 0.4,

	-- Grounded leap: pop straight up at GroundLeapUp studs/sec under GroundLeapGravityScale x gravity, so
	-- it rises ~17 studs and slams back down. Symmetric arc → impact speed == GroundLeapUp (a hard slam).
	GroundLeapUp = 110,
	GroundLeapGravityScale = 2.0,
	-- Flat ground has no fall height to scale from, so a grounded stomp lands at this fixed power.
	GroundStompPower = 1.7,
}

-- Time (s) for the grounded leap to rise and return to ground: 2 * v / (g * scale).
local LEAP_AIRTIME = (2 * CONFIG.GroundLeapUp) / (KART_GRAVITY * CONFIG.GroundLeapGravityScale)

-- Distance from the kart straight down to the ground (≈0 when grounded), + that point.
local function fallHeight(kart: Model): (number, Vector3)
	local origin = Karts.getPos(kart)
	if not origin then return 0, Vector3.zero end
	local rcp = RaycastParams.new()
	rcp.FilterType = Enum.RaycastFilterType.Exclude
	rcp.IgnoreWater = true
	local sceneRoot = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	rcp.FilterDescendantsInstances = if sceneRoot then { sceneRoot } else {}
	local hit = workspace:Raycast(origin, Vector3.new(0, -CONFIG.GroundProbeStuds, 0), rcp)
	if hit then
		return math.max(0, origin.Y - hit.Position.Y), hit.Position
	end
	return 0, origin
end

-- 1 (light stomp) → MaxPower (heavy) by fall height.
local function powerFor(fallH: number): number
	return 1 + (CONFIG.MaxPower - 1) * math.clamp(fallH / CONFIG.FullFallStuds, 0, 1)
end

-- Spawn one authored VFX node at `cf`, emit for a beat, then clean up. Attachments ride
-- a temp anchor part (can't live in workspace directly). `flat` lays it on the ground.
local function spawnVfx(clone: Instance?, cf: CFrame, flat: boolean)
	if not clone then
		return
	end
	local placeCF = if flat then cf * CFrame.Angles(math.rad(-90), 0, 0) else cf
	local toClean: Instance = clone
	if clone:IsA("Attachment") then
		local host = Instance.new("Part")
		host.Size = Vector3.one
		host.Transparency = 1
		host.Anchored = true
		host.CanCollide = false
		host.CanQuery = false
		host.CanTouch = false
		host.CFrame = placeCF
		clone.Parent = host
		host.Parent = MatchScene.localVfxParent()
		toClean = host
	elseif clone:IsA("BasePart") then
		clone.Anchored = true
		clone.CanCollide = false
		clone.CanQuery = false
		clone.CanTouch = false
		clone.CFrame = placeCF
		clone.Parent = MatchScene.localVfxParent()
	elseif clone:IsA("Model") then
		if clone.PrimaryPart then
			clone:PivotTo(placeCF)
		end
		clone.Parent = MatchScene.localVfxParent()
	else
		clone:Destroy()
		return
	end
	local function enable(on: boolean)
		if clone:IsA("ParticleEmitter") then
			(clone :: any).Enabled = on
		end
		for _, d in clone:GetDescendants() do
			if d:IsA("ParticleEmitter") then
				d.Enabled = on
			end
		end
	end
	enable(true)
	task.delay(CONFIG.RocksEmitSeconds, function()
		enable(false)
	end)
	Debris:AddItem(toClean, 2.5)
end

-- Server-authoritative stomp: fling + stun every opponent near the spot below the caster. Fling (not
-- knockback) so grounded karts actually launch. `forcedPower` overrides fall-height scaling (a grounded
-- leap has no fall height to read at touchdown, so it lands at a fixed power).
local function performStomp(ownerId: number, forcedPower: number?)
	local kart = Karts.findByOwner(ownerId)
	local casterCF = Karts.getCFrame(kart)
	if not kart or not casterCF then return end

	local fallH, groundPos = fallHeight(kart)
	local power = forcedPower or powerFor(fallH)
	local range = CONFIG.BaseRangeStuds * power

	for _, opp in Karts.opponents(ownerId) do
		if not opp.body.Parent then continue end
		local flat = (Karts.getPos(opp.kart) or opp.body.Position) - groundPos
		flat = Vector3.new(flat.X, 0, flat.Z)
		if flat.Magnitude <= range then
			local dir = if flat.Magnitude > 1e-3 then flat.Unit else casterCF.RightVector
			Effects.fling(opp.kart, dir, CONFIG.BaseFlingOut * power, CONFIG.BaseFlingUp * power)
			Effects.stun(opp.kart, CONFIG.BaseStunSeconds * power)
			ActionFeed.report(ownerId, opp.ownerId, "DiveStomp")
		end
	end
end

-- The RocksEffect + dust plume + Stomp sound at the impact point below the caster (its CURRENT spot, so
-- a leap lands its burst where the kart touches down).
local function playImpactFx(ownerId: number, kartModel: Model?)
	local kart = kartModel or Karts.findByOwner(ownerId)
	local body = Karts.getBody(kart)
	if not kart or not body then return end

	local _, groundPos = fallHeight(kart)
	local impactCF = CFrame.new(groundPos + Vector3.new(0, 0.2, 0))

	spawnVfx(
		Assets.get("DiveStomp", "VFX/RocksEffect") or Assets.get("BlackHole", "VFX/RocksEffect"),
		impactCF,
		true
	)

	local vfxFolder = Assets.getFolder("DiveStomp", "VFX")
	if vfxFolder then
		for _, child in vfxFolder:GetChildren() do
			if child.Name ~= "RocksEffect" then
				spawnVfx(child:Clone(), impactCF, false)
			end
		end
	end

	Assets.playSound("DiveStomp", "Stomp", body)
end

-- act.airborne is stamped by the client from the caster's kart state at cast time (same field the
-- airborne Variant matches on). A grounded cast leaps first; an airborne cast dive-bombs immediately.
local function castWasAirborne(ctxIn: any): boolean
	return ctxIn ~= nil and ctxIn.act ~= nil and ctxIn.act.airborne == true
end

return Runtime.compile({
	Id = "DiveStomp",
	Name = "Dive Stomp",
	Icon = "🦶",
	Disabled = true,
	Description = "Ground-pound — cast mid-air to dive-bomb down; the higher you fall, the heavier the stomp.",
	Cooldown = 9.0,
	-- AoE is handled in OnServerActivated (scaled by fall), so no fixed Range here.
	Shape = "self",

	Preview = function(kart, kit, ctx)
		-- ANTICIPATION → ACTION: leap up, hang at the apex, then SLAM straight down (the descent
		-- accelerates in). Impact effects fire at the ACTUAL touchdown, not mid-air.
		local APEX = 17
		local UP, HANG, DROP = 0.34, 0.14, 0.22
		local IMPACT = UP + HANG + DROP
		kit.anim(IMPACT + 0.03, function(_, el)
			local y
			if el < UP then
				y = math.sin((el / UP) * (math.pi / 2)) * APEX
			elseif el < UP + HANG then
				y = APEX
			else
				local d = math.min((el - UP - HANG) / DROP, 1)
				y = APEX * (1 - d * d)
			end
			return CFrame.new(0, math.max(y, 0), 0)
		end)

		-- REACTION: impact at touchdown — ground cracks, dust plume erupts, kart shudders. The CAMERA
		-- jolt lives in CAMERA.DiveStomp, timed to this same IMPACT (0.70s).
		task.delay(IMPACT, function()
			kit.shake(4, 0.5)
			kit.sound("Stomp", 0.8)
			kit.authored("ground", nil, nil, 3) -- lift the crack/plume a bit off the floor
		end)
	end,

	-- GROUNDED cast: pop the kart straight up, then let a heavy gravityScale slam it back down (the
	-- windup). The Integrator skips its takeoff block for an ability launch (onGround already false), so
	-- this airHorizontalVel/verticalVel survives — the same path Jump uses. Momentum is preserved along
	-- the current heading so you keep your racing line through the stomp.
	Steps = {
		{
			prim = "apply",
			on = "driver",
			fn = function(state, _act)
				-- Small lift to register airborne, clamped so the roof can't teleport through a ceiling.
				state.position = state.position + Vector3.new(0, Karts.ceilingClampedLift(state.position, 4), 0)
				state.onGround = false
				state.justLeftGround = true
				-- Clear any stale ramp-arc flag so ONLY our gravityScale governs the fall (keeps LEAP_AIRTIME
				-- exact regardless of the live JumpGravityScale tuning).
				state.jumpArc = false
				state.verticalVel = CONFIG.GroundLeapUp
				-- Seed horizontal from current momentum (the takeoff block that normally does this is
				-- skipped), so the kart carries its speed through the arc instead of landing dead.
				state.airHorizontalVel = MathUtil.forwardFromYaw(state.velDirAngle) * math.max(state.velocity, 0)
				state.gravityScale = CONFIG.GroundLeapGravityScale
				state.gravityScaleUntil = os.clock() + LEAP_AIRTIME + 1.0
				state.cameraFollowAirUntil = os.clock() + LEAP_AIRTIME + 0.5
			end,
		},
	},

	-- AIRBORNE cast plunges the caster straight down (driver-predicted) — a true dive-bomb.
	Variants = {
		{
			match = function(act)
				return act.airborne == true
			end,
			steps = {
				{
					prim = "apply",
					on = "driver",
					fn = function(state, _act)
						state.verticalVel = CONFIG.DiveSpeed
						state.onGround = false
						state.justLeftGround = true
					end,
				},
			},
		},
	},

	-- Server AoE. Grounded: delay to touchdown so the fling lands when the kart hits (and re-reads
	-- opponents at that moment, since they may have moved). Airborne: hit immediately as it dives.
	OnServerActivated = function(ownerId: number, ctxIn: any)
		if castWasAirborne(ctxIn) then
			performStomp(ownerId, nil)
		else
			task.delay(LEAP_AIRTIME, function()
				performStomp(ownerId, CONFIG.GroundStompPower)
			end)
		end
	end,

	-- Cosmetics (every client): impact burst + Stomp sound, timed to the touchdown for a grounded leap.
	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?, ctxIn: any)
		if castWasAirborne(ctxIn) then
			playImpactFx(ownerId, kartModel)
		else
			task.delay(LEAP_AIRTIME, function()
				playImpactFx(ownerId, kartModel)
			end)
		end
	end,
})
