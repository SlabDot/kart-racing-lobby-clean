--@title: BotDriver
--[[@description:
	Race bots driven by the REAL kart system. A bot is a real kart instance (KartService:SpawnBotKart
	→ the same rig players get: clone/weld/collision/probe + Tick state/world/stats), with NO Player.
	The server runs the authoritative kart sim `Tick.run` for each bot every fixed step with synthetic
	AI input (steer toward the next checkpoint, cruise throttle), writes the resulting pose to Body, and
	streams KartPoseBroadcast so every client renders it via the normal RemoteKartView — i.e. bots
	accelerate, corner, follow terrain and bounce off walls like a human driver, and cast a self
	ability now and then. Bots live on a match layer (MatchId) in that match's scene.

	Each match runs on its own arena instance, so its checkpoints are passed in (waypoints are kept
	per layer); the loaded single CurrentMap / a circle is only a fallback when none are given.

	Two entry points:
	  • spawnMatch(layer, count, base, checkpoints)         — bot-only isolation match; bots drive now.
	  • spawnOnPads(layer, pads, from, n, lock, checkpoints, teamIds?) — fill a real Match's start grid;
	      spawn `lock`ed (parked on the line) until release(layer) at GO. teamIds[i] sets bot i's TeamId
	      (else "FFA"), so formatted matches (2v2 …) split into teams on the scoreboard.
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
local MapService = require(ServerScriptService.Services.Map.MapService)

local BotDriver = {}

-- Tuning
local STEER_GAIN = 2.2 -- proportional yaw-error → steer gain (saturates past ~0.45 rad off)
local REACH = 22 -- studs from a checkpoint before advancing to the next
local TARGET_SPEED = 42 -- studs/s cruise; throttle releases above it so bots aren't flat-out
local CAST_EVERY = 3.0 -- seconds floor between bot ability casts (real Cooldown wins if larger)
local STARTUP_GRACE = 10 -- seconds at the start of a race before bots may cast (no instant-spam)
local MAX_TICKS_PER_FRAME = 4 -- sim catch-up cap per Heartbeat, mirrors OwnKartView
local BROADCAST_HZ = 20 -- bot pose stream rate; RemoteKartView interpolates between updates
local STUCK_TICKS = 90 -- fixed steps (~1.5s) of no progress → skip a waypoint + nudge
local FALL_BELOW = 90 -- studs under the lowest checkpoint → recover to current waypoint

type Bot = {
	inst: any,
	layer: string,
	ownerId: number,
	abilityId: string?,
	wp: number,
	tick: number,
	seq: number,
	nextCast: number,
	stuck: number,
	lastDir: Vector3,
	locked: boolean,
	lastSend: number,
	lastSteer: number,
}

local bots: { Bot } = {}
local conn: RBXScriptConnection? = nil
local abilityServiceRef: any = nil -- set in ensureRunning; used to relay bot cast anims
local accumulator = 0
-- Per-match arena: each layer runs on its own map instance, so waypoints/fall plane are keyed by layer.
local waypointsByLayer: { [string]: { Vector3 } } = {}
local fallYByLayer: { [string]: number } = {}
local castAbilities: { string } = {}
local ownerCounter = 0
local stopIfEmpty: () -> () -- forward decl: the Heartbeat (defined below) prunes + calls it

-- This match's ordered track waypoints: the passed-in checkpoints (the match's arena instance), the
-- legacy single CurrentMap if none were passed, else a circle around `base`.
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

local function ensureWaypoints(layer: string, basePos: Vector3, checkpoints: { Vector3 }?)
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

local function addBot(layer: string, cf: CFrame, locked: boolean, teamId: string?)
	if #castAbilities == 0 then
		castAbilities = resolveCastAbilities()
	end
	ownerCounter += 1
	local ownerId = -(100000 + ownerCounter) -- stable negative id, never a real UserId
	local kartId = "Kart" .. ((ownerCounter - 1) % 8 + 1)
	local inst = KartService:SpawnBotKart(kartId, cf, {
		OwnerUserId = ownerId,
		MatchId = layer,
		TeamId = teamId or "FFA",
		SimBot = true,
	})
	if not inst then
		return
	end
	if locked then
		inst.kartModel:SetAttribute("Parked", true) -- peers' contact resolver ignores it while held
	end
	local _, yaw = cf:ToOrientation()
	table.insert(bots, {
		inst = inst,
		layer = layer,
		ownerId = ownerId,
		abilityId = castAbilities[(#bots % math.max(#castAbilities, 1)) + 1],
		wp = 1,
		tick = 0,
		seq = 0,
		nextCast = os.clock() + STARTUP_GRACE + (#bots % 3),
		stuck = 0,
		lastDir = forwardFromYaw(yaw),
		locked = locked,
		lastSend = 0,
		lastSteer = 0,
	})
end

-- Steer (-1..1) that turns the bot toward the current waypoint, advancing it on arrival.
local function aiSteer(b: Bot): number
	local wps = waypointsByLayer[b.layer]
	if not wps then
		return 0
	end
	local pos = b.inst.state.position
	local target = wps[b.wp]
	local flat = Vector3.new(target.X - pos.X, 0, target.Z - pos.Z)
	if flat.Magnitude <= REACH then
		b.wp = (b.wp % #wps) + 1
		target = wps[b.wp]
		flat = Vector3.new(target.X - pos.X, 0, target.Z - pos.Z)
	end
	local dir = if flat.Magnitude > 0.1 then flat.Unit else b.lastDir
	b.lastDir = dir
	-- Sim forward = forwardFromYaw(yaw) = (-cos, 0, sin); the yaw that faces `dir` is atan2(dz, -dx).
	local desiredYaw = math.atan2(dir.Z, -dir.X)
	-- The integrator does yaw -= steer*rate*dt, so to turn toward desiredYaw steer = (yaw - desiredYaw).
	local err = MathUtil.shortestArcDelta(b.inst.state.yaw, desiredYaw)
	return math.clamp(err * STEER_GAIN, -1, 1)
end

-- Drop the bot back onto its current waypoint (fell off the track / wedged).
local function recover(b: Bot)
	local wps = waypointsByLayer[b.layer]
	if not wps then
		return
	end
	local st = b.inst.state
	st.position = wps[b.wp] + Vector3.new(0, 6, 0)
	st.velocity = 0
	st.verticalVel = 0
	st.onGround = false
	b.stuck = 0
end

-- One fixed sim step for one bot: real Tick.run only — pose write + streaming
-- happen once per Heartbeat in writeBot (a catch-up frame running 2-4 substeps
-- would otherwise PivotTo/stream each one; only the last pose matters). A locked
-- bot still runs the sim but with neutral, braked input — so it ground-snaps and
-- SITS on its pad exactly like a held player (no driving, no drift), instead of
-- hovering frozen at its spawn height.
local function stepBot(b: Bot)
	local inst = b.inst
	if not (inst.kartModel.Parent and inst.rootPart.Parent) then
		return
	end
	local state = inst.state

	if not b.locked and state.position.Y < (fallYByLayer[b.layer] or -math.huge) then
		recover(b)
	end

	local steer = if b.locked then 0 else aiSteer(b)
	b.lastSteer = steer
	b.tick += 1
	local input = {
		tick = b.tick,
		steer = steer,
		-- Held: fully neutral (no gas/brake/steer) like a locked player — friction + ground-snap hold
		-- it on the pad. Racing: ease off above the cruise speed. (brake-at-standstill can mean reverse.)
		throttle = not b.locked and math.abs(state.velocity) < TARGET_SPEED,
		brake = false,
		drift = false,
		slow = false,
	}

	-- Mirror the driver client's pre-tick setup, then run the authoritative sim.
	Wallcast.setCurrentKart(inst.rootPart, inst.overlapProbe)
	Tick.run(state, input, inst.world, inst.stats)
	-- Pump server-stamped ability effects (slow/knockback/brakesCut/stun/fling/…) into the bot's state,
	-- post-tick like OwnKartView does for a player, so bots actually react to abilities used on them.
	Effects.apply(state, inst.kartModel, inst.stats)

	-- Stuck watchdog (racing only — a held bot is meant to sit still, never skip ahead).
	if not b.locked and math.abs(state.velocity) < 3 then
		b.stuck += 1
		local wps = waypointsByLayer[b.layer]
		if b.stuck >= STUCK_TICKS and wps then
			b.wp = (b.wp % #wps) + 1
			state.velocity = 12
			state.velDirAngle = state.yaw
			b.stuck = 0
		end
	else
		b.stuck = 0
	end
end

-- Per-Heartbeat pose write + throttled stream, after all of this frame's substeps.
local function writeBot(b: Bot, remote: any, now: number)
	local inst = b.inst
	if not (inst.kartModel.Parent and inst.rootPart.Parent) then
		return
	end
	local state = inst.state

	-- Authoritative pose write (yaw-only), same as Inbound does for a human driver.
	local model = inst.kartModel
	model:PivotTo(CFrame.new(state.position) * CFrame.fromOrientation(0, state.yaw, 0))
	model:SetAttribute("Drifting", state.drift)
	model:SetAttribute("OnGround", state.onGround)
	model:SetAttribute("BoostActive", state.boostTimer > 0)
	model:SetAttribute("Speed", state.velocity)
	model:SetAttribute("DriftTier", state.driftTier)

	-- Stream pose so every client's RemoteKartView interpolates it (the exact shape the kart
	-- owner's client sends in KartService/Net/Inbound), throttled to BROADCAST_HZ.
	if remote and now - b.lastSend >= 1 / BROADCAST_HZ then
		b.lastSend = now
		b.seq += 1
		remote:FireAllClients(b.ownerId, state.position, state.yaw, state.velocity, b.lastSteer, state.collidedThisTick, b.seq, now)
	end
end

local function poseRemote(): any
	local events = ReplicatedStorage:FindFirstChild("Events")
	local r = events and events:FindFirstChild("KartPoseBroadcast")
	return if r and r:IsA("UnreliableRemoteEvent") then r else nil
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
	local AbilityService = require(ServerScriptService.Services.AbilityService)
	AbilityService.setBotApplyHook(BotDriver.applyAbility) -- so bots run the driver-half of their casts
	abilityServiceRef = AbilityService -- for relaying bot cast anims (broadcastBotAnim)
	local remote = poseRemote()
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
				writeBot(b, remote, now)
			end
		end
		for _, b in bots do
			if not b.locked and b.abilityId and now >= b.nextCast then
				-- Respect the ability's real cooldown (CAST_EVERY is just a floor), so bots don't spam
				-- abilities with effectively no cooldown.
				local cfg = AbilityConfigs.get(b.abilityId)
				local cd = math.max(CAST_EVERY, (cfg and cfg.Cooldown) or CAST_EVERY)
				b.nextCast = now + cd
				pcall(AbilityService.forceActivate, b.ownerId, b.abilityId)
				-- One cast per frame across the whole grid: a packed match can't fire N casts (each a
				-- multicast + ability logic + VFX) in a single frame and hitch the server/clients.
				break
			end
		end
	end)
end

-- Bot-only isolation match: bots lined up across the start (around `base`) facing checkpoint 1 and
-- driving the track immediately.
function BotDriver.spawnMatch(layer: string, count: number, base: CFrame, checkpoints: { Vector3 }?)
	ensureWaypoints(layer, base.Position, checkpoints)
	local first = waypointsByLayer[layer][1]
	local basePos = base.Position
	local flat = Vector3.new(first.X - basePos.X, 0, first.Z - basePos.Z)
	local heading = if flat.Magnitude > 1 then flat.Unit else base.LookVector
	local headingYaw = math.atan2(heading.Z, -heading.X)
	local perp = Vector3.new(-heading.Z, 0, heading.X)

	ensureRunning() -- start the loop first so bots drive the moment each one appears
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
function BotDriver.spawnOnPads(layer: string, pads: { BasePart }, fromIndex: number, count: number, lock: boolean, checkpoints: { Vector3 }?, teamIds: { string }?): number
	if #pads > 0 then
		ensureWaypoints(layer, pads[1].Position, checkpoints)
	end
	-- Face bots down the track (toward waypoint 1), not the raw pad rotation — kart forward is
	-- local -X, so pad.CFrame alone leaves them sideways. One shared heading keeps the grid
	-- parallel; matches Match.spawnGrid. Falls back to the raw pad pose with no waypoints.
	local headingYaw: number? = nil
	local layerWps = waypointsByLayer[layer]
	local wp = layerWps and layerWps[1]
	if wp and #pads > 0 then
		local sum = Vector3.zero
		for _, p in pads do
			sum += p.Position
		end
		local d = wp - sum / #pads
		local flat = Vector3.new(d.X, 0, d.Z)
		if flat.Magnitude > 1e-3 then
			local h = flat.Unit
			headingYaw = math.atan2(h.Z, -h.X)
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
	for _, b in bots do
		if b.layer == layer then
			b.locked = false
			b.inst.kartModel:SetAttribute("Parked", nil)
			b.nextCast = math.max(b.nextCast, castFloor)
		end
	end
end

function BotDriver.count(): number
	return #bots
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
	fallYByLayer[layer] = nil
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
	table.clear(fallYByLayer)
	accumulator = 0
end

return BotDriver
