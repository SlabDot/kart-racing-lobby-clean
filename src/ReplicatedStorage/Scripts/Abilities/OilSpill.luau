--!strict
--@title: Abilities.OilSpill
-- Leaks a slick ribbon of oil behind the kart; crossing it costs the wheel and the brakes.

local RunService = game:GetService("RunService")

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))
local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local Assets = require(script.Parent.Util:WaitForChild("Assets"))
local Effects = require(script.Parent.Util:WaitForChild("Effects"))
local Traps = require(script.Parent.Util:WaitForChild("Traps"))
local Scope = require(script.Parent.Util:WaitForChild("Scope"))
local MatchScene = require(script.Parent.Parent:WaitForChild("MatchScene"))
local ActionFeed = require(script.Parent.Parent:WaitForChild("ActionFeed"))
local Log = require(script.Parent.Parent:WaitForChild("Log"))

local ABILITY_ID = "OilSpill"
local OIL_RIG = "Models/DefaultOilSpill"

local CONFIG = {
	-- The kart leaks for LeakSeconds straight, and the ribbon is laid one SegmentStuds of ROAD at a
	-- time -- by distance, not on a timer. A fixed time step makes each segment as long as the kart
	-- is fast, and since a segment's sprite count is capped, boost speed doubled the area each one
	-- had to cover and halved how dense the oil looked. Fixed length = the same oil at any speed;
	-- going faster buys you more segments, not thinner ones.
	LeakSeconds = 3,
	SegmentStuds = 55,
	-- ...but cut on TIME too, whichever comes first. On distance alone the first oil at 50 studs/s
	-- landed 1.1s after the press and 55 studs back -- off the screen behind a driver who had just
	-- pressed the button and was looking for it.
	MaxSegmentSeconds = 0.45,
	-- A patch on the press itself, CENTRED on the drop point rather than trailing back from it, so
	-- the answer to "did it work" is never a wait and never behind you.
	StarterStuds = 18,
	SampleSeconds = 0.1,
	-- Bounds the cost of a boosted cast, which covers twice the road in the same three seconds.
	MaxSegments = 14,
	-- How far AHEAD of the rear mount the oil lands. A flat offset can only be right at one speed:
	-- half a kart length at a crawl, and gone behind you within a frame at boost. So it is a LEAD --
	-- clearance off the nose plus the distance the kart covers in DropLeadSeconds -- which keeps the
	-- spill in shot at any pace. Capped, or a boosted kart leads the drop clean off a corner.
	-- You cannot trip your own oil, so laying it ahead of yourself is free.
	DropForwardStuds = 12,
	DropLeadSeconds = 0.22,
	MaxDropForwardStuds = 55,
	-- Pull the lead IN through a corner. The drop point swings sideways at lead * yawRate, which
	-- at a hard turn is most of the kart's own speed -- so the trail whips across the road and
	-- the segments end up pointing across your line instead of down it. Leading less while
	-- turning also puts the oil back under the kart, which is where it belongs in a corner.
	TurnLeadDamping = 0.9,
	LeakBehindStuds = 4,

	SlickWidthStuds = 15,
	-- Wider than half the paint: the trip test is against the segment's centre LINE, so this is what
	-- makes clipping the edge of a visible slick actually count.
	TripHalfWidthStuds = 9,
	-- Each segment is spent by the first kart that crosses it, so this is only how long an UNUSED
	-- stretch of oil waits for one.
	SlickLifetimeSeconds = 5,

	-- Sanity bounds on one segment. Under Min the kart has barely moved and the segments would stack
	-- on each other; over Max is a respawn or a teleport, not a drift, and would paint a stripe
	-- across the map.
	MinSegmentStuds = 3,
	MaxSegmentStuds = 150,
	GroundProbeStuds = 24,
	-- Ground level: jump the slick and it misses.
	AirDodgeStuds = 8,

	SlipSteerFactor = 0.35, -- steering authority left on the oil (SlimeThrow's blind leaves 0.55)
	SlipWanderRad = math.rad(34),
	SlipSpeedCap = 0.88,
	SlipSeconds = 1.2,
	BrakesCutSeconds = 0.7,
	-- Sounds/Spill is the press, Sounds/Skid the moment a kart goes through it.
	CastVolume = 0.6,
	HitVolume = 0.65,
	-- A ribbon is many traps, and driving ALONG one trips several within a second. The effects
	-- refreshing is the point; the CLIP stacking on itself is just noise, so it gets one crossing's
	-- worth. Longer than the 1.44s clip, so it can never overlap itself.
	HitSoundCooldown = 1.6,
}

-- The authored rig IS the oil. There is no procedural slab under it: an opaque one buried every
-- splat that spawned inside it and read as a black box rather than as the art. The emitters are a
-- Box VOLUME with almost no speed and VelocityPerpendicular orientation, so the splats spawn
-- anywhere inside the host part and lie flat -- sizing the host to the slick is what spreads them
-- over the ribbon, and count and scale have to follow the area or a road-width slick reads as
-- spatter.
local RIG = {
	SplatLifeSeconds = 2.5,
	SplatScale = 2.6, -- authored at ~3 studs, which is one puddle; a lane of oil needs ~8
	-- Tuned by eye against the rendered patch, not by nominal sprite area: these are 4x4 flipbooks
	-- with wide transparent margins, so the ink on the ground is a fraction of the quad and an
	-- area-based estimate reads three times denser than it looks.
	SpritesPerSquareStud = 1 / 16,
	MinSprites = 12,
	MaxSprites = 56,
	HostHeightStuds = 0.6,
	-- Centre of the host above the road, so the splats sit ON the surface with a little scatter.
	HostLiftStuds = 0.3,
}

local PROBE_UP = 6

-- Client-wide: the only kart that can trip a trap on this client is the local one, so one latch
-- covers every segment of every caster's ribbon.
local lastSkidAt = 0

local probeParams = RaycastParams.new()
probeParams.FilterType = Enum.RaycastFilterType.Exclude
probeParams.IgnoreWater = true

-- Road surface under `p`, or nil over a void. The whole match scene is excluded so a kart, its VFX
-- or an earlier slick never reads as ground.
local function groundAt(p: Vector3): (Vector3?, Vector3?)
	local root = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	probeParams.FilterDescendantsInstances = if root then { root } else {}
	local hit = workspace:Raycast(p + Vector3.new(0, PROBE_UP, 0),
		Vector3.new(0, -(PROBE_UP + CONFIG.GroundProbeStuds), 0), probeParams)
	if not hit then return nil, nil end
	return hit.Position, hit.Normal
end

local function forwardOf(kart: Model?): Vector3
	local cf = Karts.getCFrame(kart)
	-- Kart forward is the Body's local -X, NOT LookVector.
	local f = if cf then -cf.RightVector else Vector3.zAxis
	f = Vector3.new(f.X, 0, f.Z)
	return if f.Magnitude > 1e-3 then f.Unit else Vector3.zAxis
end

-- Lead the drop along the ARC the kart is on, not along its nose. A straight lead throws the drop
-- wide of the racing line through a corner -- further the faster and tighter the turn -- which is
-- what stopped the oil landing under the driver. Integrated in a few steps rather than solved: the
-- closed form buys nothing at this size and is easy to get the sign wrong in.
local ARC_STEPS = 6
local MAX_ARC_SECONDS = 0.5
local function leadFrom(origin: Vector3, forward: Vector3, distance: number, yawRate: number, speed: number): Vector3
	if distance <= 0 then return origin end
	-- The REAL travel time, not the lead constant -- clamping it to DropLeadSeconds under-bent the
	-- arc at exactly the speeds the lead is longest. Capped only to stop a kart at a crawl projecting
	-- its yaw over an absurd horizon and curling the drop back on itself.
	local travelTime = math.min(distance / math.max(speed, 1), MAX_ARC_SECONDS)
	local rot = CFrame.fromAxisAngle(Vector3.yAxis, yawRate * travelTime / ARC_STEPS)
	local step = distance / ARC_STEPS
	local p, f = origin, forward
	for _ = 1, ARC_STEPS do
		p += f * step
		f = rot:VectorToWorldSpace(f)
	end
	return p
end

-- The three oil emitters are authored at flat opacity, for a puddle that is simply there; the sheen
-- flare fades itself. Only the flat ones are rescaled and given fade ends -- the flare is already
-- road-sized and enlarging it would wash the slick out.
local function isSplat(e: ParticleEmitter): boolean
	local kp = e.Transparency.Keypoints
	return kp[1].Value == kp[#kp].Value
end

local function scaledSeq(seq: NumberSequence, mult: number): NumberSequence
	local out = {}
	for _, k in seq.Keypoints do
		table.insert(out, NumberSequenceKeypoint.new(k.Time, k.Value * mult, k.Envelope * mult))
	end
	return NumberSequence.new(out)
end

-- Hold the splat at its authored opacity but fade it in and out, so one expiring over a slick that
-- is still there dissolves instead of popping.
local function easedOff(seq: NumberSequence): NumberSequence
	local held = seq.Keypoints[1].Value
	return NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.12, held),
		NumberSequenceKeypoint.new(0.85, held),
		NumberSequenceKeypoint.new(1, 1),
	})
end

-- A patch of oil: the authored rig, resized to `width` x `length` and dressed to cover it. Anchored,
-- collision-scrubbed, un-parented and unplaced -- the caller owns both. Nil if the asset is missing.
local function buildOilPatch(width: number, length: number, life: number): BasePart?
	local rig = Assets.get(ABILITY_ID, OIL_RIG)
	if not (rig and rig:IsA("BasePart")) then
		if rig then rig:Destroy() end
		return nil
	end

	local emitters: { ParticleEmitter } = {}
	local authoredRate = 0
	for _, d in rig:GetDescendants() do
		if d:IsA("ParticleEmitter") then
			table.insert(emitters, d)
			authoredRate += d.Rate
		end
	end

	local sprites = math.clamp(width * length * RIG.SpritesPerSquareStud, RIG.MinSprites, RIG.MaxSprites)
	for _, d in emitters do
		-- Each emitter keeps its authored SHARE of the spill, so the sheen flare stays as rare
		-- against the splats as it was authored to be, however big the patch is.
		local share = if authoredRate > 0 then d.Rate / authoredRate else 1 / math.max(#emitters, 1)
		d.Lifetime = NumberRange.new(RIG.SplatLifeSeconds)
		d.Rate = sprites * share / RIG.SplatLifeSeconds
		if isSplat(d) then
			d.Size = scaledSeq(d.Size, RIG.SplatScale)
			d.Transparency = easedOff(d.Transparency)
		end
		-- Box/Volume emission is sized by the PART an emitter sits on, so the three authored onto
		-- VFX_Attachment would have pooled at one point however big the host got. The attachment sits
		-- at identity, so moving them onto the host loses nothing.
		d.Parent = rig
	end

	rig.Anchored = true
	rig.Size = Vector3.new(width, RIG.HostHeightStuds, length)
	Traps.scrubCollidable(rig)

	-- The spill is DOWN the instant the patch is laid. On rate alone it took a full splat-life to
	-- reach density, by which point the caster is a couple of hundred studs away and the trail they
	-- just laid is still filling in behind them -- so the oil was never there when anyone looked.
	-- Emission volume is the host's size, so Emit spreads the burst over the whole patch.
	-- Rate was just set to this emitter's share of `sprites` per splat-life, so that product IS its
	-- share of a full patch.
	for _, d in emitters do
		d:Emit(math.round(d.Rate * RIG.SplatLifeSeconds))
	end

	-- Stop feeding the patch one splat-life early, so the last sprites fade out WITH it rather than
	-- outliving it or being cut off mid-fade.
	task.delay(life - RIG.SplatLifeSeconds, function()
		for _, d in emitters do
			if d.Parent then d.Enabled = false end
		end
	end)
	return rig
end

local function foul(ownerId: number, victimKart: Model)
	Effects.slip(victimKart, {
		steer = CONFIG.SlipSteerFactor,
		wander = CONFIG.SlipWanderRad,
		cap = CONFIG.SlipSpeedCap,
		duration = CONFIG.SlipSeconds,
	})
	Effects.brakesCut(victimKart, CONFIG.BrakesCutSeconds)
	local victimId = victimKart:GetAttribute("OwnerUserId")
	ActionFeed.report(ownerId, if type(victimId) == "number" then victimId else nil, ABILITY_ID)
end

local function spawnSlick(ownerId: number, a: Vector3, na: Vector3, b: Vector3, nb: Vector3)
	local length = (b - a).Magnitude
	local up = na + nb
	up = if up.Magnitude > 1e-3 then up.Unit else Vector3.yAxis

	local oil = buildOilPatch(CONFIG.SlickWidthStuds, length, CONFIG.SlickLifetimeSeconds)
	if not oil then return end

	local container = Instance.new("Model")
	container.Name = "OilSlick"
	oil.Name = "Slick"
	oil.CFrame = CFrame.lookAt(a:Lerp(b, 0.5) + up * RIG.HostLiftStuds, b, up)
	oil.Parent = container
	container.PrimaryPart = oil
	container.Parent = MatchScene.propsFolderForOwner(ownerId)

	local scope = Scope.new()
	Traps.bindLifecycle(scope, container)
	-- Segment rather than point: the slick is a ribbon, and a radius around its centre would leave
	-- most of what the player can see inert.
	Traps.watchSegment(scope, ownerId, container, function() return a end, function() return b end,
		CONFIG.TripHalfWidthStuds, {
			-- Spent by the first kart across it. Victim-authoritative, so it vanishes on the client
			-- that took the hit; everyone else still sees oil the segment can no longer be spent on.
			destroyOnHit = true,
			airDodgeStuds = CONFIG.AirDodgeStuds,
			onHit = function(victimKart)
				foul(ownerId, victimKart)
				local body = Karts.getBody(victimKart)
				if body and os.clock() - lastSkidAt >= CONFIG.HitSoundCooldown then
					lastSkidAt = os.clock()
					Assets.playSound(ABILITY_ID, "Skid", body, CONFIG.HitVolume)
				end
			end,
		})
	Traps.lifetime(container, CONFIG.SlickLifetimeSeconds)
end

local function watchSlickForBots(ownerId: number, layer: string, a: Vector3, b: Vector3)
	Traps.watchBots(ownerId, layer, CONFIG.SlickLifetimeSeconds, {
		test = Traps.segmentTest(a, b, CONFIG.TripHalfWidthStuds),
		destroyOnHit = true,
		airDodgeStuds = CONFIG.AirDodgeStuds,
		onHit = function(victimKart)
			foul(ownerId, victimKart)
		end,
	})
end

-- `mountAt` is where the oil leaves the kart and `lay` what a finished segment becomes: the drawn slick
-- on a client, a bot-only tripwire on the server.
local function leak(ownerId: number, kart: Model, mountAt: () -> Vector3?, lay: (Vector3, Vector3, Vector3, Vector3) -> ())

	-- Signed turn rate, measured off the kart's own heading between samples: nothing replicates it,
	-- and the integrator's yaw is not reachable from here.
	local yawRate = 0
	local prevForward, prevAt = forwardOf(kart), os.clock()
	local function trackYaw()
		local f, now = forwardOf(kart), os.clock()
		local dt = now - prevAt
		if dt > 1e-3 then
			local turn = math.atan2(prevForward:Cross(f).Y, math.clamp(prevForward:Dot(f), -1, 1))
			yawRate = math.clamp(turn / dt, -3, 3)
		end
		prevForward, prevAt = f, now
	end

	-- Where the oil hits the road right now, or nil with the kart airborne / over a void.
	local function dropPoint(): (Vector3?, Vector3?)
		local mount = mountAt()
		if not mount then return nil, nil end
		local speed = math.abs(Karts.getSpeed(kart))
		local lead = math.min(CONFIG.DropForwardStuds + speed * CONFIG.DropLeadSeconds,
			CONFIG.MaxDropForwardStuds)
		lead = math.max(lead / (1 + math.abs(yawRate) * CONFIG.TurnLeadDamping), CONFIG.DropForwardStuds)
		local pos, normal = groundAt(leadFrom(mount, forwardOf(kart), lead, yawRate, speed))
		if pos then return pos, normal end
		-- The lead ran off the road (a corner, a crest, a jump): drop at the kart's own footprint
		-- rather than skipping the sample, so a twisty section still gets oil.
		return groundAt(mount)
	end

	task.spawn(function()
		-- One frame, so the starter patch has a real turn rate to bend its lead by instead of
		-- assuming a straight line at the exact moment a driver is most likely mid-corner.
		RunService.Heartbeat:Wait()
		trackYaw()
		local anchor: Vector3?, anchorNormal: Vector3? = dropPoint()
		Log.printf("[OilSpill] cast by %d; ground under the drop point: %s", ownerId, tostring(anchor ~= nil))
		if anchor and anchorNormal then
			local half = forwardOf(kart) * (CONFIG.StarterStuds * 0.5)
			lay(anchor - half, anchorNormal, anchor + half, anchorNormal)
		end

		local laid = 0
		local lastCut = os.clock()
		local deadline = lastCut + CONFIG.LeakSeconds
		while os.clock() < deadline and laid < CONFIG.MaxSegments do
			task.wait(CONFIG.SampleSeconds)
			if not kart.Parent then break end
			trackYaw()
			local pos, normal = dropPoint()
			-- An airborne sample is SKIPPED, not a reset: at speed the kart is off the ground over
			-- every crest, and dropping the anchor there meant a fast bumpy straight laid nothing at
			-- all. The MaxSegment guard below is what still refuses to bridge a real teleport.
			if not (pos and normal) then continue end
			if not (anchor and anchorNormal) then
				anchor, anchorNormal = pos, normal
				continue
			end
			local span = (pos - anchor).Magnitude
			local due = span >= CONFIG.SegmentStuds
				or (os.clock() - lastCut >= CONFIG.MaxSegmentSeconds and span >= CONFIG.MinSegmentStuds)
			if span > CONFIG.MaxSegmentStuds then
				anchor, anchorNormal = pos, normal
				lastCut = os.clock()
			elseif due then
				lay(anchor, anchorNormal, pos, normal)
				laid += 1
				anchor, anchorNormal = pos, normal
				lastCut = os.clock()
			end
		end

		-- Flush the tail, so the trail ends where the leak did rather than at the last whole segment.
		if anchor and anchorNormal and laid < CONFIG.MaxSegments and kart.Parent then
			local pos, normal = dropPoint()
			local span = if pos then (pos - anchor).Magnitude else 0
			if pos and normal and span >= CONFIG.MinSegmentStuds and span <= CONFIG.MaxSegmentStuds then
				lay(anchor, anchorNormal, pos, normal)
				laid += 1
			end
		end
		Log.printf("[OilSpill] leak finished: %d segments past the starter patch", laid)
	end)
end

local PREVIEW = { Width = 11, Length = 11, Life = 2.6, Patches = 3, Gap = 9, Beat = 0.3 }

return Runtime.compile({
	Id = ABILITY_ID,
	Name = "Oil Spill",
	Icon = "🛢️",
	Image = "rbxassetid://101509946821737",
	Description = "Leak a slick of oil. Anyone crossing it loses grip and brakes.",
	Cooldown = 20,
	-- The kart keeps leaking after the press, so the recharge starts when the trail ends.
	ActiveSeconds = CONFIG.LeakSeconds,
	-- The recharge waits out the WHOLE leak, not the usual half of it: the cooldown is meant to
	-- start once the kart has stopped spilling.
	ActiveShare = 1,
	Shape = "trap",

	-- The real rig at puddle scale. The garage is the one place a player looks straight at the art,
	-- so it must not be a stand-in -- and kit.authored cannot reach it, since that plays the VFX
	-- folder and this ability's art lives under Models.
	Preview = function(_kart, kit, _ctx)
		-- camDir points TOWARD the camera, so stepping back from the anchor subtracts it.
		local toCam: Vector3 = kit.camDir()
		for i = 0, PREVIEW.Patches - 1 do
			kit.after(i * PREVIEW.Beat, function()
				local patch = buildOilPatch(PREVIEW.Width, PREVIEW.Length, PREVIEW.Life)
				if not patch then return end
				local at: CFrame = kit.anchor("behind")
				patch.CFrame = at - toCam * (i * PREVIEW.Gap)
				patch.Parent = workspace
				kit.perish(patch, PREVIEW.Life)
			end)
		end
		kit.sound("Spill", CONFIG.CastVolume)
		kit.wobble(6, 1.1)
	end,

	OnActivated = function(ownerId: number, _abilityId: string, kartModel: Model?)
		local kart = kartModel or Karts.findByOwner(ownerId)
		local body = Karts.getBody(kart)
		if not (kart and body) then
			Log.printf("[OilSpill] cast by %d but no kart/body on this client; nothing laid", ownerId)
			return
		end
		local liveKart, liveBody = kart :: Model, body :: BasePart
		Assets.playSound(ABILITY_ID, "Spill", liveBody, CONFIG.CastVolume)
		leak(ownerId, liveKart, function(): Vector3?
			return if liveBody.Parent
				then Traps.placementBehind(liveBody, CONFIG.LeakBehindStuds, 0, liveKart, ABILITY_ID).Position
				else nil
		end, function(a, na, b, nb)
			spawnSlick(ownerId, a, na, b, nb)
		end)
	end,

	-- Bots only: a human crossing the oil is caught by their own client's watcher in spawnSlick.
	OnServerActivated = function(ownerId: number)
		local kart = Karts.findByOwner(ownerId)
		if not kart then return end
		local layer = Karts.layer(kart)
		leak(ownerId, kart, function(): Vector3?
			local cf = Traps.poseBehind(kart, CONFIG.LeakBehindStuds, 0, ABILITY_ID)
			return if cf then cf.Position else nil
		end, function(a, _na, b, _nb)
			watchSlickForBots(ownerId, layer, a, b)
		end)
	end,
})
