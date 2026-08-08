--@title: BotDriver
--[[@description:
	Race bots driven by the REAL kart system. A bot is a real kart instance (KartService:SpawnBotKart
	→ the same rig players get: clone/weld/collision/probe + Tick state/world/stats), with NO Player.
	The server runs the authoritative kart sim `Tick.run` for each bot every fixed step with synthetic
	AI input: they pure-pursuit the map's RoadNodes racing line (RoadPath plugin) when it has one, else
	fall back to road-sensing (feel for drivable ground ahead); cruise throttle either way. The pose is
	written to Body and streamed via KartPoseBroadcast so every client renders it through the normal
	RemoteKartView — bots accelerate, corner, follow terrain and bounce off walls like a human driver,
	and cast a self ability now and then. Bots live on a match layer (MatchId) in that match's scene.

	Each match runs on its own arena instance, so its checkpoints + road path are passed in (kept per
	layer); the loaded single CurrentMap / a circle is only a fallback when none are given.

	Two entry points:
	  • spawnMatch(layer, count, base, checkpoints, roadPath?)  — bot-only isolation match; bots drive now.
	  • spawnOnPads(layer, pads, from, n, lock, checkpoints, teamIds?, roadPath?) — fill a real Match's
	      start grid; spawn `lock`ed (parked on the line) until release(layer) at GO. teamIds[i] sets bot
	      i's TeamId (else "FFA"), so formatted matches (2v2 …) split into teams on the scoreboard.
	Self-contained; MatchDebug / Match drive it.
]]

local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Kart = ReplicatedStorage.Scripts.Kart
local Tick = require(Kart.Sim.Tick)
local Wallcast = require(Kart.Sim.Wall.Wallcast)
local MathUtil = require(Kart.Util.MathUtil)
local Effects = require(ReplicatedStorage.Scripts.Abilities.Util.Effects)
local AbilityConfigs = require(ReplicatedStorage.Scripts.Abilities)

local KartService = require(ServerScriptService.Services.KartService.Main)
local Import = require(script:FindFirstAncestor("Services").Import)
local MapService = Import("MapService")
local PoseBatcher = require(ServerScriptService.Services.KartService.Net.PoseBatcher)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)
local RoadPath = Import("RoadPath")
local RoundConfig = require(ReplicatedStorage.Config.RoundConfig)

local BotDriver = {}

-- Tuning
local STEER_GAIN = 2.2 -- proportional yaw-error → steer gain (saturates past ~0.45 rad off)
local TARGET_SPEED = 42 -- studs/s cruise; throttle releases above it so bots aren't flat-out
local CAST_EVERY = 3.0 -- seconds floor between bot ability casts (real Cooldown wins if larger)
local STARTUP_GRACE = 10 -- seconds at the start of a race before bots may cast (no instant-spam)
local MAX_TICKS_PER_FRAME = 4 -- sim catch-up cap per Heartbeat, mirrors OwnKartView
-- Bot pose stream rate. Matches the human driver stream (30Hz) rather than undercutting it: the
-- viewer's buffer and prediction horizon are sized from the BATCH cadence, so a kart that only
-- appears in two batches out of three is systematically staler than everything around it and holds
-- fewer snapshots than prediction needs. 20 was cheap when remote karts were purely interpolated and
-- half a send interval of staleness just vanished into the buffer.
local BROADCAST_HZ = 30
local STUCK_TICKS = 60 -- fixed steps (~1s) nose-in-a-wall before we reverse to peel off (no teleport)
local FALL_BELOW = 150 -- studs under the track before a genuinely-fallen bot is set back on its pad

-- Racing line: when the map has a RoadNodes chain (RoadPath plugin), bots pure-pursuit it — steer at
-- a point this many studs ahead along the chain. Falls back to road-sensing (below) on maps with no path.
local NODE_LOOKAHEAD_STUDS = 14
local NODE_ADVANCE_WINDOW = 10 -- forward nodes scanned each step to keep the "current node" tracking

-- Road-follow sensing: bots drive AHEAD and steer to keep drivable ground under the nose, so they
-- follow the track continuously (like a real driver) instead of hopping target-to-target.
local SENSE_LOOKAHEAD = 30 -- studs ahead the feelers probe for road
local SENSE_FAN_DEGS = { 0, -16, 16, -34, 34, -54, 54, -78, 78 } -- angles off forward; first with road wins
local SENSE_DROP_TOL = 20 -- |groundY - kartY| within this = drivable; beyond = edge / wall / drop-off
local SENSE_CAST_UP = 12 -- feeler starts just above road height (below arches/tubes, so overhangs don't read as walls)
local SENSE_CAST_DOWN = 55

type Bot = {
	inst: any,
	layer: string,
	ownerId: number,
	kartId: string,
	teamId: string,
	abilityId: string?,
	wp: number,
	nodeIdx: number, -- current position on the RoadNodes chain (0 = no path, sensing instead)
	tick: number,
	seq: number,
	nextCast: number,
	stuck: number,
	lastDir: Vector3,
	locked: boolean,
	-- Measured d(chassis Y)/dt from the last sim tick, for the pose stream's world velocity.
	vertRate: number?,
	lastSend: number,
	lastSteer: number,
	sense: RaycastParams?, -- road-sensing feeler filter (excludes the bot's own kart)
	spawnCF: CFrame?, -- start pose; a genuinely-fallen bot is set back here
	home: CFrame?, -- set for permanently-parked training dummies; resetDummy snaps back to it
	lastBcastPos: Vector3?, -- dummies only: last streamed pose, to stream just while moving
	lastBcastYaw: number?,
}

local bots: { Bot } = {}
local conn: RBXScriptConnection? = nil
local abilityServiceRef: any = nil -- set in ensureRunning; used to relay bot cast anims
local accumulator = 0
-- Per-match arena: each layer runs on its own map instance, so waypoints/fall plane are keyed by layer.
local waypointsByLayer: { [string]: { Vector3 } } = {}
local nodePathByLayer: { [string]: RoadPath.Path } = {}
local fallYByLayer: { [string]: number } = {}
-- Per-layer "the race is live" gate for bot ability casts: true from release() (GO) until the race ends
-- (stopCasting). Bots keep driving/posing for the podium, but stop casting the instant the race is over.
local castLiveByLayer: { [string]: boolean } = {}
local castAbilities: { string } = {}
local ownerCounter = 0
local stopIfEmpty: () -> () -- forward decl: the Heartbeat (defined below) prunes + calls it

-- The layer's spawn-heading reference + fall plane. Bots STEER by road-sensing (aiSteer), not by
-- following these — they only give the start grid a down-track facing and set the fall-recover plane.
local function buildWaypoints(base: Vector3, checkpoints: { Vector3 }?): { Vector3 }
	local pts: { Vector3 } = {}
	if checkpoints then
		for _, c in checkpoints do
			table.insert(pts, c)
		end
	end
	if #pts < 2 then
		pts = {}
		local _, _, gameLogic = MapService:GetCurrent()
		local folder = gameLogic and gameLogic:FindFirstChild("Checkpoints")
		if folder then
			local byIndex: { [number]: Vector3 } = {}
			for _, c in folder:GetChildren() do
				if c:IsA("BasePart") then
					local idx = tonumber(c.Name:match("^Checkpoint(%d+)$"))
					if idx then
						byIndex[idx] = c.Position
					end
				end
			end
			local i = 1
			while byIndex[i] do
				table.insert(pts, byIndex[i])
				i += 1
			end
		end
	end
	if #pts < 2 then
		pts = {}
		for a = 0, 11 do
			local ang = math.rad(a * 30)
			table.insert(pts, base + Vector3.new(math.cos(ang) * 80, 0, math.sin(ang) * 80))
		end
	end
	return pts
end

local function ensureWaypoints(layer: string, basePos: Vector3, checkpoints: { Vector3 }?, roadPath: RoadPath.Path?)
	if roadPath and not nodePathByLayer[layer] then
		nodePathByLayer[layer] = roadPath
	end
	if waypointsByLayer[layer] then
		return
	end
	local wps = buildWaypoints(basePos, checkpoints)
	waypointsByLayer[layer] = wps
	local minY = math.huge
	for _, p in wps do
		if p.Y < minY then
			minY = p.Y
		end
	end
	fallYByLayer[layer] = minY - FALL_BELOW
end

-- Self-cast player abilities (no CanActivate target gate) so a bot can fire one without a victim.
local function resolveCastAbilities(): { string }
	local out = {}
	for _, id in AbilityConfigs.playerIds() do
		local cfg = AbilityConfigs.get(id)
		if cfg and not AbilityConfigs.isDisabled(id) and not cfg.CanActivate then
			table.insert(out, id)
		end
	end
	if #out == 0 then
		local ids = AbilityConfigs.playerIds()
		if ids[1] then
			table.insert(out, ids[1])
		end
	end
	return out
end

local function forwardFromYaw(yaw: number): Vector3
	return Vector3.new(-math.cos(yaw), 0, math.sin(yaw))
end

-- Rotate a flat (XZ) direction about Y by `a` radians.
local function rotateY(v: Vector3, a: number): Vector3
	local c, s = math.cos(a), math.sin(a)
	return Vector3.new(v.X * c - v.Z * s, 0, v.X * s + v.Z * c)
end

-- True if there's drivable ground ~SENSE_LOOKAHEAD studs along `dir`: a downward feeler there hits
-- something within SENSE_DROP_TOL of the kart's height (flat road / gentle ramp), not a cliff or gap.
local function roadAhead(pos: Vector3, dir: Vector3, params: RaycastParams?): boolean
	local probe = pos + dir * SENSE_LOOKAHEAD
	local hit = workspace:Raycast(probe + Vector3.new(0, SENSE_CAST_UP, 0), Vector3.new(0, -SENSE_CAST_DOWN, 0), params)
	return hit ~= nil and math.abs(hit.Position.Y - pos.Y) <= SENSE_DROP_TOL
end

-- Publish the bot's one ability (and how long until it can cast again) on its kart, the only channel a
-- spectator's ability row reads. Lazy Import: AbilityService pulls in Round.LapService, same reason
-- ensureRunning takes it late.
local function stampBotAbility(b: Bot, cdSeconds: number?)
	local model = b.inst.kartModel
	if not (model and b.abilityId) then
		return
	end
	Import("AbilityService").stampBotLoadout(model, b.abilityId, cdSeconds)
end

local function addBot(layer: string, cf: CFrame, locked: boolean, teamId: string?, home: CFrame?, kartIdOverride: string?): Bot?
	if #castAbilities == 0 then
		castAbilities = resolveCastAbilities()
	end
	ownerCounter += 1
	local ownerId = -(100000 + ownerCounter) -- stable negative id, never a real UserId
	local kartId = kartIdOverride or ("Kart" .. ((ownerCounter - 1) % 8 + 1))
	local inst = KartService:SpawnBotKart(kartId, cf, {
		OwnerUserId = ownerId,
		MatchId = layer,
		TeamId = teamId or "FFA",
		SimBot = true,
		BotLabel = "Bot " .. ownerCounter, -- what UI shows in place of a username (action feed, nameplates)
		-- home is dummy-only; flag it pre-parent so the client nameplate can special-case it.
		IsTrainingDummy = if home ~= nil then true else nil,
		-- Anchor for broadcast position quantization (spawn point); set pre-parent so it replicates
		-- with the kart. Server encodes offsets from inst.poseOrigin, spectator decodes with this.
		PoseOrigin = cf.Position,
	})
	if not inst then
		return nil
	end
	inst.poseOrigin = cf.Position
	if locked then
		inst.kartModel:SetAttribute("Parked", true) -- peers' contact resolver ignores it while held
	end
	local sense = RaycastParams.new()
	sense.FilterType = Enum.RaycastFilterType.Exclude
	sense.IgnoreWater = true
	sense.FilterDescendantsInstances = { inst.kartModel }
	local _, yaw = cf:ToOrientation()
	local layerPath = nodePathByLayer[layer]
	local bot: Bot = {
		inst = inst,
		layer = layer,
		ownerId = ownerId,
		kartId = kartId,
		teamId = teamId or "FFA",
		abilityId = castAbilities[(#bots % math.max(#castAbilities, 1)) + 1],
		wp = 1,
		nodeIdx = if layerPath then RoadPath.nearestIndex(layerPath, cf.Position) else 0,
		tick = 0,
		seq = 0,
		nextCast = os.clock() + STARTUP_GRACE + (#bots % 3),
		stuck = 0,
		lastDir = forwardFromYaw(yaw),
		locked = locked,
		lastSend = 0,
		lastSteer = 0,
		sense = sense,
		spawnCF = cf,
		home = home,
	}
	table.insert(bots, bot)
	stampBotAbility(bot, bot.nextCast - os.clock())
	return bot
end

-- Steer (-1..1) that keeps the kart driving onto road AHEAD: probe a fan of directions off the
-- current heading and turn toward the first (closest-to-straight) one that still has drivable ground.
-- No waypoints, no targets — the kart just follows the track under its nose.
local function aiSteer(b: Bot): number
	local st = b.inst.state
	local pos = st.position
	local fwd = forwardFromYaw(st.yaw)
	local chosen: Vector3? = nil
	for _, deg in SENSE_FAN_DEGS do
		local dir = rotateY(fwd, math.rad(deg))
		if roadAhead(pos, dir, b.sense) then
			chosen = dir
			break
		end
	end
	if not chosen then
		-- Boxed in (wall/edge every way we look): keep turning the way we last turned to swing out.
		return if b.lastSteer >= 0 then 1 else -1
	end
	b.lastDir = chosen
	-- Sim forward = forwardFromYaw(yaw) = (-cos, 0, sin); the yaw facing `dir` is atan2(dz, -dx).
	local desiredYaw = math.atan2(chosen.Z, -chosen.X)
	local err = MathUtil.shortestArcDelta(st.yaw, desiredYaw)
	return math.clamp(err * STEER_GAIN, -1, 1)
end

-- Pure-pursuit along the map's RoadNodes racing line: track the current node, then steer toward a
-- point NODE_LOOKAHEAD_STUDS further along the chain. Because the nodes sit on the road centre this
-- keeps bots on the racing line (smoother + more predictable than blind sensing). nil → no path here,
-- so stepBot falls back to aiSteer.
local function aiSteerNodes(b: Bot): number?
	local path = nodePathByLayer[b.layer]
	if not path then
		return nil
	end
	local st = b.inst.state
	local pos = st.position
	b.nodeIdx = RoadPath.track(path, pos, b.nodeIdx, NODE_ADVANCE_WINDOW)
	local target = RoadPath.lookahead(path, b.nodeIdx, NODE_LOOKAHEAD_STUDS)
	local dir = Vector3.new(target.X - pos.X, 0, target.Z - pos.Z)
	if dir.Magnitude < 1e-3 then
		return nil
	end
	dir = dir.Unit
	b.lastDir = dir
	local desiredYaw = math.atan2(dir.Z, -dir.X)
	local err = MathUtil.shortestArcDelta(st.yaw, desiredYaw)
	return math.clamp(err * STEER_GAIN, -1, 1)
end

-- One fixed sim step for one bot: real Tick.run only — pose write + streaming happen once per
-- Heartbeat in writeBot. A locked bot runs the sim with neutral, braked input so it ground-snaps and
-- SITS on its pad like a held player. A racing bot road-follows (aiSteer); if it noses into a wall and
-- stalls it briefly REVERSES to peel off — never a teleport.
local function stepBot(b: Bot)
	local inst = b.inst
	if not (inst.kartModel.Parent and inst.rootPart.Parent) then
		return
	end
	local state = inst.state

	-- Genuine fall off the map (usually an ability fling) — set it back on its start pad. Rare: the
	-- road-sensing keeps bots on the track, so this is a safety net, not per-tick recovery.
	if not b.locked and b.spawnCF and state.position.Y < (fallYByLayer[b.layer] or -math.huge) then
		local cf = b.spawnCF :: CFrame
		local _, yaw = cf:ToOrientation()
		state.position = cf.Position + Vector3.new(0, 4, 0)
		state.yaw = yaw
		state.velDirAngle = yaw
		state.velocity = 0
		state.verticalVel = 0
		state.airHorizontalVel = nil
		b.stuck = 0
	end

	local steer = if b.locked then 0 else (aiSteerNodes(b) or aiSteer(b))
	b.lastSteer = steer
	b.tick += 1

	-- Unwedge without teleporting: after ~STUCK_TICKS of crawling (nose in a wall), reverse for a
	-- short burst while still steering, which peels the kart off; then try forward again.
	local reversing = false
	if not b.locked and math.abs(state.velocity) < 3 then
		b.stuck += 1
		if b.stuck >= STUCK_TICKS then
			reversing = true
			if b.stuck >= STUCK_TICKS + 24 then
				b.stuck = 0
			end
		end
	else
		b.stuck = 0
	end

	local input = {
		tick = b.tick,
		steer = steer,
		-- Held bots idle. Racing: throttle up to the cruise speed, unless reversing to unwedge
		-- (brake at a standstill drives the kart backward).
		throttle = not b.locked and not reversing and math.abs(state.velocity) < TARGET_SPEED,
		brake = reversing,
		drift = false,
		slow = false,
	}

	-- Mirror the driver client's pre-tick setup, then run the authoritative sim.
	Wallcast.setCurrentKart(inst.rootPart, inst.overlapProbe)
	local prevY = state.position.Y
	Tick.run(state, input, inst.world, inst.stats)
	-- Same measurement OwnKartView takes: the grounded world velocity is flat without it, so a bot on
	-- a slope would stream a vector spectators predict a flat path from (see MathUtil.worldVelocity).
	b.vertRate = (state.position.Y - prevY) / (inst.stats.FixedDt or (1 / 60))
	-- Pump server-stamped ability effects (slow/knockback/brakesCut/stun/fling/…) into the bot's state,
	-- post-tick like OwnKartView does for a player, so bots actually react to abilities used on them.
	Effects.apply(state, inst.kartModel, inst.stats)
end

-- Per-Heartbeat pose write + throttled stream, after all of this frame's substeps.
local function writeBot(b: Bot, now: number)
	local inst = b.inst
	if not (inst.kartModel.Parent and inst.rootPart.Parent) then
		return
	end
	local state = inst.state

	-- Physical Body NOT written per-tick (see Inbound): it auto-replicated to every client for nothing.
	-- Server readers use inst.state via KartRegistry / the Karts.getPos provider. DEFAULT-OFF rollback
	-- gate: set workspace Kart_ServerWriteBody=true to restore the old anchored write.
	local model = inst.kartModel
	if workspace:GetAttribute("Kart_ServerWriteBody") == true then
		inst.rootPart.CFrame = CFrame.new(state.position) * CFrame.fromOrientation(0, state.yaw, 0)
	end
	-- Effect-sync attributes. DEBUG GATE: Kart_ReplicateAttrs=false skips them (measure attr share).
	if workspace:GetAttribute("Kart_ReplicateAttrs") ~= false then
		model:SetAttribute("Drifting", state.drift)
		model:SetAttribute("OnGround", state.onGround)
		model:SetAttribute("BoostActive", state.boostTimer > 0)
		-- DriftTier rides the pose broadcast below (see Inbound), not a global reliable attribute.
	end
	-- Speed no longer replicated (see Inbound) -- it was the recv hog. DEFAULT-OFF rollback gate.
	if workspace:GetAttribute("Kart_ReplicateSpeed") == true then
		model:SetAttribute("Speed", math.round(state.velocity)) -- rounded: no-op if unchanged
	end

	-- Stream pose so every client's RemoteKartView interpolates it (same Blink KartPose the human
	-- driver's client produces via KartService/Net/Inbound). Match bots throttle to BROADCAST_HZ.
	-- Parked DUMMIES instead stream every frame WHILE they move (so a knock reads smoothly, not at a
	-- laggy 20Hz) and go silent once settled — no bandwidth while they sit. b.layer is the bot's
	-- MatchId (passed to SpawnBotKart), so no attribute read on the hot path.
	local shouldSend = false
	if b.home ~= nil then
		local moved = b.lastBcastPos == nil
			or (state.position - b.lastBcastPos).Magnitude > 0.03
			or math.abs(state.yaw - (b.lastBcastYaw or state.yaw)) > 0.004
		if moved then
			b.lastBcastPos = state.position
			b.lastBcastYaw = state.yaw
			shouldSend = true
		end
	elseif now - b.lastSend >= 1 / BROADCAST_HZ then
		b.lastSend = now
		shouldSend = true
	end
	-- SUB-GATE to pinpoint the pose hog: Kart_PoseDummies = parked training dummies (enqueue every
	-- moved frame; the PoseBatcher flush caps the wire rate) vs Kart_PoseBots = match bots.
	local subGate = if b.home ~= nil then "Kart_PoseDummies" else "Kart_PoseBots"
	if shouldSend
		and workspace:GetAttribute("Kart_PoseBroadcast") ~= false
		and workspace:GetAttribute(subGate) ~= false then
		local px, py, pz = MathUtil.encodePoseOffset(state.position, inst.poseOrigin)
		-- Bots are rewound like drivers, so a cast aimed at one resolves the same way. Their pose is
		-- server-simulated, so the stamp is simply now.
		KartRegistry.recordPose(inst, workspace:GetServerTimeNow(), state.position, state.yaw)
		-- Enqueue; PoseBatcher flushes one packed batch per layer at the rebroadcast rate. That flush
		-- rate also caps this dummy every-moved-frame stream for free (latest-wins per slot).
		local bvx, bvy, bvz = MathUtil.encodePoseVel(MathUtil.worldVelocity(
			state.onGround, state.velocity, state.velDirAngle, state.verticalVel, state.airHorizontalVel,
			b.vertRate))
		PoseBatcher.enqueue(b.layer or "", {
			slot = inst.poseSlot,
			px = px,
			py = py,
			pz = pz,
			vx = bvx,
			vy = bvy,
			vz = bvz,
			yaw = state.yaw,
			collided = state.collidedThisTick,
			driftTier = state.driftTier,
			-- Same three cosmetic bools the human path packs (PoseBatcher Flags), so a bot's flames
			-- and flips survive Kart_ReplicateAttrs being off exactly like a player's.
			drift = state.drift == true,
			onGround = state.onGround == true,
			boost = (state.boostTimer or 0) > 0,
			recvT = workspace:GetServerTimeNow(),
		})
	end
end

-- Server-side stand-in for the client's AbilityClient: run an ability's driver-half (cfg.Apply) on a
-- bot's predicted sim state, so a clientless bot actually reacts to the abilities it casts (boost,
-- shield, jump, ...). Registered as AbilityService's bot-apply hook; called when a clientless owner casts.
function BotDriver.applyAbility(ownerId: number, abilityId: string, act: any)
	local cfg = AbilityConfigs.get(abilityId)
	if not (cfg and cfg.Apply) then
		return
	end
	for _, b in bots do
		if b.ownerId == ownerId then
			local ok, err = pcall(cfg.Apply, b.inst.state, act)
			if not ok then
				warn(string.format("[BotDriver] Apply %q for bot %d errored: %s", abilityId, ownerId, tostring(err)))
			end
			-- Relay the one-shot cast anim the Apply staged so every client's RemoteKartView plays it
			-- on the bot (the server stand-in for AbilityClient's KartAnimRelay:FireServer).
			local anim = b.inst.state.pendingAnim
			b.inst.state.pendingAnim = nil
			if anim and abilityServiceRef then
				abilityServiceRef.broadcastBotAnim(ownerId, anim)
			end
			return
		end
	end
end

local function ensureRunning()
	if conn then
		return
	end
	local AbilityService = Import("AbilityService")
	AbilityService.setBotApplyHook(BotDriver.applyAbility) -- so bots run the driver-half of their casts
	abilityServiceRef = AbilityService -- for relaying bot cast anims (broadcastBotAnim)
	accumulator = 0
	conn = RunService.Heartbeat:Connect(function(dt)
		-- Drop bots whose kart was destroyed externally (scene wiped / despawned without clearLayer)
		-- so the loop can't spin on zombies and stopIfEmpty() actually disconnects when none remain.
		local hasDead = false
		for _, b in bots do
			if not (b.inst.kartModel.Parent and b.inst.rootPart.Parent) then
				hasDead = true
				break
			end
		end
		if hasDead then
			local alive: { Bot } = {}
			for _, b in bots do
				if b.inst.kartModel.Parent and b.inst.rootPart.Parent then
					table.insert(alive, b)
				else
					KartService:DestroyBotKart(b.inst) -- frees the octree node too
				end
			end
			bots = alive
			stopIfEmpty()
		end
		if #bots == 0 then
			return
		end
		local fixedDt = bots[1].inst.stats.FixedDt or (1 / 60)
		accumulator = math.min(accumulator + dt, fixedDt * MAX_TICKS_PER_FRAME)
		local stepped = false
		while accumulator >= fixedDt do
			accumulator -= fixedDt
			stepped = true
			for _, b in bots do
				stepBot(b)
			end
		end
		local now = os.clock()
		if stepped then
			for _, b in bots do
				writeBot(b, now)
			end
		end
		for _, b in bots do
			if not b.locked and castLiveByLayer[b.layer] and b.abilityId and now >= b.nextCast then
				-- Respect the ability's DECLARED cooldown (CAST_EVERY is just a floor), so bots don't spam
				-- abilities with effectively no cooldown. BaseCooldown, not Cooldown: the latter is clamped
				-- to 0.5s in Studio for spam-testing, which had every bot recasting on the 3s floor and
				-- burying the action feed under casts that could never happen live.
				local cfg = AbilityConfigs.get(b.abilityId)
				local cd = math.max(CAST_EVERY, (cfg and (cfg.BaseCooldown or cfg.Cooldown)) or CAST_EVERY)
				b.nextCast = now + cd
				pcall(AbilityService.forceActivate, b.ownerId, b.abilityId)
				stampBotAbility(b, cd)
				-- One cast per frame across the whole grid: a packed match can't fire N casts (each a
				-- multicast + ability logic + VFX) in a single frame and hitch the server/clients.
				break
			end
		end
	end)
end

-- Bot-only isolation match: bots lined up across the start (around `base`) facing checkpoint 1 and
-- driving the track immediately.
function BotDriver.spawnMatch(layer: string, count: number, base: CFrame, checkpoints: { Vector3 }?, roadPath: RoadPath.Path?)
	ensureWaypoints(layer, base.Position, checkpoints, roadPath)
	local first = waypointsByLayer[layer][1]
	local basePos = base.Position
	local flat = Vector3.new(first.X - basePos.X, 0, first.Z - basePos.Z)
	local heading = if flat.Magnitude > 1 then flat.Unit else base.LookVector
	local headingYaw = math.atan2(heading.Z, -heading.X)
	local perp = Vector3.new(-heading.Z, 0, heading.X)

	ensureRunning() -- start the loop first so bots drive the moment each one appears
	castLiveByLayer[layer] = true -- isolation match: these bots race + cast immediately (no GO gate)
	-- Spread spawns across frames: a full grid spawned in one synchronous loop hitches when the match
	-- starts ("goes to the bots"). Each SpawnBotKart clones a rig, so a few per frame keeps it smooth.
	task.spawn(function()
		for i = 1, count do
			local pos = basePos + perp * ((i - (count + 1) / 2) * 9) + Vector3.new(0, 3, 0)
			addBot(layer, CFrame.new(pos) * CFrame.fromOrientation(0, headingYaw, 0), false)
			if i % 3 == 0 then
				task.wait()
			end
		end
	end)
end

-- Fill a real Match's start grid: spawn up to `count` bots on pads[from], pads[from+1], … keeping
-- each pad's orientation (down the track), `lock`ed on the line until release(layer). Returns count.
function BotDriver.spawnOnPads(layer: string, pads: { BasePart }, fromIndex: number, count: number, lock: boolean, checkpoints: { Vector3 }?, teamIds: { string }?, roadPath: RoadPath.Path?): number
	if #pads > 0 then
		ensureWaypoints(layer, pads[1].Position, checkpoints, roadPath)
	end
	-- Face bots down the track, not the raw pad rotation — kart forward is local -X, so pad.CFrame
	-- alone leaves them sideways. The road-node tangent at the grid is the true down-track direction;
	-- a chord to waypoint 1 skews when that marker sits past the first bend. Waypoint 1 is the fallback
	-- for node-less maps. One shared heading keeps the grid parallel; matches GridCamera.trackForward.
	local headingYaw: number? = nil
	if #pads > 0 then
		local sum = Vector3.zero
		for _, p in pads do
			sum += p.Position
		end
		local centre = sum / #pads
		local tangent = roadPath and RoadPath.headingAt(roadPath, centre)
		if not tangent then
			local wp = (waypointsByLayer[layer] or {})[1]
			if wp then
				local flat = Vector3.new(wp.X - centre.X, 0, wp.Z - centre.Z)
				if flat.Magnitude > 1e-3 then
					tangent = flat.Unit
				end
			end
		end
		if tangent then
			headingYaw = math.atan2(tangent.Z, -tangent.X)
		end
	end
	local spawned = 0
	for i = 0, count - 1 do
		local pad = pads[fromIndex + i]
		if not pad then
			break
		end
		local cf
		if headingYaw then
			cf = CFrame.new(pad.Position + Vector3.new(0, pad.Size.Y / 2 + 3, 0)) * CFrame.fromOrientation(0, headingYaw, 0)
		else
			cf = pad.CFrame + Vector3.new(0, pad.Size.Y / 2 + 3, 0)
		end
		addBot(layer, cf, lock, teamIds and teamIds[i + 1])
		spawned += 1
	end
	ensureRunning()
	return spawned
end

-- Release every held bot on `layer` (called at GO) so they start driving.
function BotDriver.release(layer: string)
	-- The race truly starts at GO (release), not when the locked grid was built. Push the first
	-- cast STARTUP_GRACE seconds past now so bots aren't flinging abilities the instant the lights go.
	local castFloor = os.clock() + STARTUP_GRACE
	castLiveByLayer[layer] = true
	-- Bots sim server-side and never read the mirrored attribute, so stamp the start-line no-bump
	-- grace straight onto their state (same deadline the drivers get from SetLockedForRound).
	local noBump = if RoundConfig.StartNoBumpTime > 0
		then workspace:GetServerTimeNow() + RoundConfig.StartNoBumpTime
		else nil
	for _, b in bots do
		if b.layer == layer then
			b.locked = false
			b.inst.kartModel:SetAttribute("Parked", nil)
			b.inst.state.noBumpUntil = noBump
			b.nextCast = math.max(b.nextCast, castFloor)
			stampBotAbility(b, b.nextCast - os.clock()) -- the opening wait, as the drivers' own row shows it
		end
	end
end

-- Race over: bots stop casting abilities at once (they keep driving/posing so the podium can pose the
-- winners) — call this when the race ends, before the PostRace showcase.
function BotDriver.stopCasting(layer: string)
	castLiveByLayer[layer] = nil
end

-- Training test DUMMIES: permanently-locked bots that hold a HOME pose. A locked bot already runs
-- the sim + Effects.apply every step, so it sits still yet reacts to abilities cast on it
-- (knockback/fling/slow/…); it never drives, casts, or releases. TrainingDummyService places them
-- (layer "" = the free-roam Lobby scene, so training players share their layer and can target them)
-- and calls resetDummy once a dummy's been knocked around or abandoned. Returns the kart Models.
function BotDriver.spawnDummies(specs: { { cf: CFrame, kartId: string? } }): { { model: Model, home: CFrame } }
	ensureRunning()
	local out: { { model: Model, home: CFrame } } = {}
	for _, s in specs do
		local bot = addBot("", s.cf, true, "FFA", s.cf, s.kartId)
		if bot then
			-- Locked (neutral input, no driving) but NOT parked: clear the contact-ignore flag so
			-- players physically collide with the dummies instead of driving through them.
			bot.inst.kartModel:SetAttribute("Parked", nil)
			table.insert(out, { model = bot.inst.kartModel, home = s.cf })
		end
	end
	return out
end

-- Wipe every stamped effect and snap a dummy back to its home pose at rest.
function BotDriver.resetDummy(ownerId: number)
	for _, b in bots do
		if b.ownerId == ownerId and b.home then
			local st = b.inst.state
			local _, yaw = b.home:ToOrientation()
			st.position = b.home.Position
			st.yaw = yaw
			st.velDirAngle = yaw
			st.velocity = 0
			st.verticalVel = 0
			st.airHorizontalVel = nil
			st.boostTimer = 0
			st.boostMagnitude = 0
			st.onGround = false
			Effects.clear(b.inst.kartModel) -- every kind + its onClear (e.g. NoCollide group restore)
			b.inst.kartModel:SetAttribute("ShieldActive", nil)
			return
		end
	end
end

-- Shove a dummy along `dir` at `speed` studs/sec (a ram from a player kart). We drive the sim's
-- OWN velocity + travel direction so the grounded integrator carries it (a direct position nudge
-- gets re-settled by ground-snap/collide-slide); neutral-input drag then coasts it to a stop when
-- the push ends. Only raises speed, so it won't fight a faster shove already in progress.
function BotDriver.pushDummy(ownerId: number, dir: Vector3, speed: number)
	for _, b in bots do
		if b.ownerId == ownerId and b.home then
			local flat = Vector3.new(dir.X, 0, dir.Z)
			if flat.Magnitude > 1e-3 then
				local u = flat.Unit
				local st = b.inst.state
				st.velDirAngle = math.atan2(u.Z, -u.X) -- sim forward = (-cos, 0, sin)
				if (st.velocity or 0) < speed then
					st.velocity = speed
				end
			end
			return
		end
	end
end

-- Point a dummy AT something and hold a cruise. Distinct from pushDummy, which is a shove: it sets
-- only the travel direction, and the grounded sim then pulls that back toward the kart's own heading.
-- A locked dummy steers 0, so its heading never changes and a pushed one drives off along whatever
-- way it spawned facing regardless of where you aim it. This turns the CHASSIS too, and holds the
-- speed rather than only raising it. Debug rigs only (RampTestBot) -- not a gameplay path.
function BotDriver.aimDummy(ownerId: number, dir: Vector3, speed: number)
	for _, b in bots do
		if b.ownerId == ownerId then
			local flat = Vector3.new(dir.X, 0, dir.Z)
			if flat.Magnitude > 1e-3 then
				local u = flat.Unit
				local yaw = math.atan2(u.Z, -u.X) -- sim forward = (-cos, 0, sin)
				local st = b.inst.state
				st.yaw = yaw
				st.velDirAngle = yaw
				st.velocity = speed
			end
			return
		end
	end
end

function BotDriver.despawnDummy(ownerId: number)
	local kept: { Bot } = {}
	for _, b in bots do
		if b.ownerId == ownerId then
			KartService:DestroyBotKart(b.inst)
		else
			table.insert(kept, b)
		end
	end
	bots = kept
	stopIfEmpty()
end

function BotDriver.count(): number
	return #bots
end

-- The racer bots on `layer` (training dummies, which carry a `home`, excluded), for the end-of-race
-- scoreboard. Bots aren't lap-tracked, so callers rank them after the human finishers.
function BotDriver.roster(layer: string): { { ownerId: number, kartId: string, teamId: string } }
	local out = {}
	for _, b in bots do
		if b.layer == layer and not b.home then
			table.insert(out, { ownerId = b.ownerId, kartId = b.kartId, teamId = b.teamId })
		end
	end
	return out
end

function stopIfEmpty()
	if #bots == 0 then
		if conn then
			conn:Disconnect()
			conn = nil
		end
		accumulator = 0
	end
end

-- Destroy only the bots on `layer` (one match's bots) and drop that arena's waypoints.
function BotDriver.clearLayer(layer: string)
	local kept: { Bot } = {}
	for _, b in bots do
		if b.layer == layer then
			KartService:DestroyBotKart(b.inst)
		else
			table.insert(kept, b)
		end
	end
	bots = kept
	waypointsByLayer[layer] = nil
	nodePathByLayer[layer] = nil
	fallYByLayer[layer] = nil
	castLiveByLayer[layer] = nil
	stopIfEmpty()
end

function BotDriver.clearAll()
	if conn then
		conn:Disconnect()
		conn = nil
	end
	for _, b in bots do
		KartService:DestroyBotKart(b.inst)
	end
	bots = {}
	table.clear(waypointsByLayer)
	table.clear(nodePathByLayer)
	table.clear(fallYByLayer)
	table.clear(castLiveByLayer)
	accumulator = 0
end

return BotDriver
