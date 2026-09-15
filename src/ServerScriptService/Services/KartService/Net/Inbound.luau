--!strict
-- Copyright (c) 2026 Catalinz9. All Rights Reserved. Part of the proprietary kart system -- unauthorized use prohibited. See LICENSE.
--@title: Network
--[[
Server-side remote wiring for KartService: the driver pose stream
(KartPoseUpdate -> Body.CFrame + KartPoseBroadcast), a debug-only coin
adjust, the cooldowned unstuck request, plus team/equip/drive-enable.
Rate-limit state is per-player; cleanup hooks to PlayerRemoving.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Shared = ReplicatedStorage:WaitForChild("Scripts")
local Kart = Shared:WaitForChild("Kart")
local Wallcast = require(Kart:WaitForChild("Sim"):WaitForChild("Wall"):WaitForChild("Wallcast"))
local MathUtil = require(Kart:WaitForChild("Util"):WaitForChild("MathUtil"))
local RateLimit = require(Shared:WaitForChild("RateLimit"))
local MatchLayer = require(Shared:WaitForChild("MatchLayer"))
local PoseRelevance = require(script.Parent:WaitForChild("PoseRelevance"))
local PoseBatcher = require(script.Parent:WaitForChild("PoseBatcher"))
local PoseGuard = require(script.Parent:WaitForChild("PoseGuard"))
local KartRegistry = require(script.Parent.Parent:WaitForChild("Registry"))
local Net = require(ReplicatedStorage:WaitForChild("Net"))
local Log = require(Shared:WaitForChild("Log"))
local ItemStats = require(script:FindFirstAncestor("Services").Import)("ItemStatsService")

-- All kart/ability networking is on vanilla RemoteEvents under
-- ReplicatedStorage.Events (Zap codegen was too fragile for the hot paths).
-- `Remotes`, not `Network`: this module's own table is called Network.
local Remotes = require(Shared:WaitForChild("Network"))

local function ensureRemote(name: string): RemoteEvent
	return Remotes.getRemoteEvent(name)
end

-- KartPoseUpdate / KartPoseBroadcast are now buffer-packed via Blink (Net), not vanilla remotes --
-- see require above. Everything else stays on the simple Events remotes.
local kartCoinDeltaRemote = ensureRemote("KartCoinDelta")
local kartUnstuckRequestRemote = ensureRemote("KartUnstuckRequest")
local kartUnstuckResultRemote = ensureRemote("KartUnstuckResult")
local kartSetTeamRemote = ensureRemote("KartSetTeam")
local kartEquipRequestRemote = ensureRemote("KartEquipRequest")
local kartEquipResultRemote = ensureRemote("KartEquipResult")
-- Round start-line gate (per-driver): enabled=false freezes the kart on the
-- line during Loading/Countdown, enabled=true releases at GO. Driver zeroes
-- input while disabled; server pins its pose updates to the slot (lockedByRound).
local kartDriveEnableRemote = ensureRemote("KartDriveEnable")

-- How far a locked kart may travel vertically from its grid slot. Down covers a pad authored above
-- the road; up covers the ground-snap lifting a kart spawned with its origin on the pad's face.
-- Horizontal is pinned outright, so these are the only slack a parked kart has.
local LOCK_SETTLE_DOWN = 40
local LOCK_SETTLE_UP = 8

-- A rebroadcast pose must be stamped with the moment the DRIVER sampled it, not the moment it reached
-- us. Stamping arrival folds wire jitter into the timestamp, so a spectator replays each segment at the
-- wrong speed -- at 30 poses/s that is ~2 render frames of rush followed by ~2 of stall, the judder you
-- see on nearby karts. Map the driver's clock onto ours with an offset ratcheted down to the
-- least-delayed packet seen (the latency floor), leaking back up only fast enough to track clock drift.
local POSE_CLOCK_LEAK = 0.002
local POSE_CLOCK_RESYNC = 1
-- The mapped time also can't predate arrival by more than the batch DTime field (u8 ms) can encode --
-- and the budget is age PLUS however long the pose then waits for a flush, which 0.25 did not leave
-- room for. DTime is written at flush time as (nowServer - recvT), so the worst case was
-- 0.25 + one flush interval = 283 ms against a 255 ms field: it saturated, and a saturated DTime
-- reconstructs a send time up to 28 ms LATER than the truth on the client. That corrupts the timebase
-- precisely during the latency spike that pushed it to the cap in the first place.
--
-- INVARIANT: POSE_CLOCK_MAX_AGE + (1 / lowest Kart_PoseHz) must stay under 0.255.
-- 0.2 leaves headroom down to a 20 Hz flush.
local POSE_CLOCK_MAX_AGE = 0.2
-- The offset floor still holds the client->server trip, which stamps a pose at ARRIVAL; take half the RTT back out.
local UPLINK_REFRESH = 1

local function poseSampleTime(inst: any, player: Player, sendTime: number, nowServer: number): number
	if sendTime ~= sendTime then return nowServer end
	local offset = nowServer - sendTime
	local est = inst.poseClockOffset
	-- Falls instantly: the first packets of a spawn are the slow ones, and a slewed fall took 5-10 s to shed them.
	if est == nil or offset < est or offset - est > POSE_CLOCK_RESYNC then
		est = offset
	else
		local elapsed = math.max(nowServer - (inst.poseClockAt or nowServer), 0)
		est = math.min(offset, est + POSE_CLOCK_LEAK * elapsed)
	end
	inst.poseClockOffset = est
	inst.poseClockAt = nowServer
	if nowServer - (inst.uplinkReadAt or -math.huge) >= UPLINK_REFRESH then
		inst.uplinkReadAt = nowServer
		inst.uplinkTrip = player:GetNetworkPing() * 0.5
	end
	local t = sendTime + est - inst.uplinkTrip
	-- Clients drop a stamp not newer than the last, so a falling estimate compresses stamps rather than reordering them.
	local lastT, lastSend = inst.poseSampleLast, inst.poseSendLast
	if lastT and lastSend and sendTime > lastSend then
		t = math.max(t, lastT + (sendTime - lastSend) * 0.5)
	end
	t = math.clamp(t, nowServer - POSE_CLOCK_MAX_AGE, nowServer)
	inst.poseSampleLast, inst.poseSendLast = t, sendTime
	return t
end

-- Debug / rollback gates read on the pose hot path. At 50 drivers x 30Hz these were ~7 workspace
-- attribute lookups per packet -- ~10k/s to re-read values that change approximately never. Cached
-- and refreshed on change instead; the comparisons downstream are unchanged, so an unset attribute
-- still reads as nil.
local flags: { [string]: any } = {}
for _, name in {
	"Kart_ServerWriteBody",
	"Kart_ReplicateAttrs",
	"Kart_ReplicateSpeed",
	"Kart_PoseBroadcast",
	"Kart_PoseFreeRoam",
	"Kart_PoseMatch",
	"Kart_CollisionLog",
} do
	flags[name] = workspace:GetAttribute(name)
	workspace:GetAttributeChangedSignal(name):Connect(function()
		flags[name] = workspace:GetAttribute(name)
	end)
end

-- The effect-sync attributes below flip rarely but were written every packet regardless (4 x 1500/s
-- at full load). Mirror them on the inst and only touch the Model when the value actually moves.
local function setIfChanged(inst: any, name: string, value: any)
	local cache = inst.attrCache
	if not cache then
		cache = {}
		inst.attrCache = cache
	end
	if cache[name] == value then
		return
	end
	cache[name] = value
	inst.kartModel:SetAttribute(name, value)
end

local Network = {}

export type Context = {
	karts: { [Player]: any },

	COIN_RATE: number,
	UNSTUCK_RATE: number,
	UNSTUCK_COOLDOWN_SECONDS: number,
	EQUIP_RATE: number,
	DEBUG_COIN_REMOTE_ENABLED: boolean,

	Unstuck: any,
	CollisionGroups: any,

	applyCoinDelta: (inst: any, delta: number) -> (),
	isDriverMounted: (player: Player, inst: any) -> boolean,
	recoveryRemaining: (player: Player) -> number,
	stampRecovery: (player: Player) -> (),
	destroyKart: (player: Player) -> (),
	rebuildServerCastFilters: (inst: any) -> (),
	setEquippedKart: (player: Player, kartId: string) -> (boolean, string?),
}

-- Fired by KartService:SetLockedForRound to flip the per-driver start-line gate.
function Network.setDriveEnabled(player: Player, enabled: boolean)
	kartDriveEnableRemote:FireClient(player, enabled)
end

function Network.attach(ctx: Context)
	PoseRelevance.start()
	local coinLimits: { [Player]: any } = {}
	local unstuckLimits: { [Player]: any } = {}
	local equipLimits: { [Player]: any } = {}

	if ctx.setEquippedKart then
		kartEquipRequestRemote.OnServerEvent:Connect(function(player, kartId)
			local limit = equipLimits[player]
			if not limit then
				limit = RateLimit.New(ctx.EQUIP_RATE or 2)
				equipLimits[player] = limit
			end
			if not limit:CheckRate(player) then return end
			if type(kartId) ~= "string" or #kartId == 0 then
				kartEquipResultRemote:FireClient(player, false, "", "BadId")
				return
			end
			local ok, reason = ctx.setEquippedKart(player, kartId)
			kartEquipResultRemote:FireClient(player,
				ok,
				if ok then kartId else "",
				if ok then "Ok" else (reason or "Failed"))
		end)
	end

	-- KartPoseUpdate: high-frequency unreliable pose stream from each driver (Blink buffer-packed).
	-- We write the pose to Body.CFrame so server-side reads (raycasts/proximity/Studio) see it, mirror
	-- cosmetic attrs, then rebroadcast (culled) to spectators via KartPoseBroadcast.
	Net.KartPoseUpdate.On(function(player, data)
		local position = data.Position
		local yaw = data.Yaw
		-- Blink guarantees the field TYPES; still guard NaN (a crafted buffer can carry NaN floats,
		-- and the sanity gate below can't catch it -- NaN comparisons are false).
		if position ~= position or yaw ~= yaw then return end
		local velocity = data.Velocity
		-- Same guard on the fields that reach inst.state: PoseGuard only ever looks at position, so a
		-- NaN velocity used to land in the state table and spread to every reader of it (LapTracker,
		-- ability targeting, the speed HUD).
		local velDirAngle = data.VelDirAngle
		if velocity ~= velocity or velDirAngle ~= velDirAngle then return end
		local collidedBool = data.Collided
		local drift = data.Drift == true
		-- Client-supplied, so bounded here like everything else on this packet. It is packed into three
		-- bits of the pose Flags byte (PoseBatcher); an out-of-range value would overflow into the
		-- drift/ground/boost bits beside it and scramble them for every viewer of this kart.
		local driftTier = math.clamp(math.floor(tonumber(data.DriftTier) or 0), 0, 4)
		local boostActive = data.BoostActive == true
		local worldVel = data.WorldVel
		local inst = ctx.karts[player]
		if not inst then return end
		local nowClock = os.clock()
		if not PoseGuard.admitPacket(inst, nowClock) then return end
		-- Start-line lock. Dropping the stream outright (what this used to do) also threw away the
		-- kart's SETTLE: it spawns at the pad's face and the client integrator is what ground-snaps it
		-- to ride height, so with no pose accepted it hung at the spawn pose for every other client
		-- through Loading + Countdown -- karts visibly floating, not falling. Pin instead of drop:
		-- horizontal and yaw are forced to the grid slot (so a hacked client still cannot roll off the
		-- line before GO -- it can't move an inch laterally), and only bounded vertical travel passes.
		if inst.lockedByRound then
			local anchor = inst.lockAnchor
			if not anchor then return end
			position = Vector3.new(
				anchor.X,
				math.clamp(position.Y, anchor.Y - LOCK_SETTLE_DOWN, anchor.Y + LOCK_SETTLE_UP),
				anchor.Z
			)
			yaw = inst.state.yaw or yaw
			-- ...and nothing on the grid drifts. The pose is pinned, but drift/boost/velocity rode the
			-- packet unchecked, so a client could spark a full mini-turbo on the line in front of
			-- everyone (and bank the drift time) while sitting still.
			drift = false
			driftTier = 0
			boostActive = false
			velocity = 0
			worldVel = Vector3.zero
		end
		-- Respawn guard: a fall/water respawn just placed this kart, but the driver may still be streaming
		-- its pre-respawn falling pose. For a shallow pit (inside the 1000-stud sanity gate below) that
		-- stale pose slips through and overwrites the fresh one, so the watchdog re-fires and the kart
		-- bounces in and out of the void until the client rebootstraps. Drop the stream until it expires.
		if inst.respawnGuardUntil and os.clock() < inst.respawnGuardUntil then return end
		-- ...and the timed guard is only a floor: a driver slower than it to rebootstrap sends its
		-- falling pose again the moment the guard lifts, which puts the kart straight back in the void
		-- and re-fires the watchdog — the respawn loop. Keep refusing poses that are themselves below
		-- would re-trigger the watchdog (below the fall plane, or inside a kill volume) until the
		-- driver sends one that wouldn't -- proof it applied the snap -- bounded by respawnHoldUntil
		-- so a driver that never acknowledges still gets its stream back.
		if inst.respawnRejectPose then
			if os.clock() >= (inst.respawnHoldUntil or 0) then
				inst.respawnRejectPose = nil
			elseif inst.respawnRejectPose(position) then
				return
			else
				inst.respawnRejectPose = nil
			end
		end
		local body = inst.rootPart
		if not body or not body.Parent then return end
		-- Plausibility gate. Replaces a flat 1000-stud jump reject, which at 30 packets/s permitted
		-- ~200x a kart's real top speed. PoseGuard bounds sustained travel to what this kart could
		-- actually do, clamping rather than dropping so a lagging driver isn't frozen for everyone
		-- else; nil means the packet is refused outright. See docs/anticheat.md.
		local admitted = PoseGuard.check(inst, player, position, nowClock)
		if not admitted then return end
		position = admitted
		-- The physical Body is NO LONGER written per-tick: it's anchored, so writing it auto-replicated
		-- its CFrame to every client -- pure waste, since clients render from the pose stream. All
		-- server-side readers now use inst.state via KartRegistry (per-tick loops) / the Karts.getPos
		-- provider (ability targeting). Left behind a DEFAULT-OFF gate purely as a rollback: set
		-- workspace Kart_ServerWriteBody=true to restore the old anchored write if a missed consumer
		-- surfaces. (If written: Body.CFrame ONLY, never model:PivotTo -- see Spawn header.)
		if flags.Kart_ServerWriteBody == true then
			body.CFrame = CFrame.new(position) * CFrame.fromOrientation(0, yaw, 0)
		end
		-- Once per packet: poseSampleTime ratchets inst.poseClockOffset, so calling it twice would
		-- advance the estimator twice. Feeds BOTH the rewind history and the rebroadcast stamp.
		local sampleT = poseSampleTime(inst, player, data.SendTime, workspace:GetServerTimeNow())
		KartRegistry.recordPose(inst, sampleT, position, yaw)
		inst.state.position = position
		inst.state.yaw = yaw
		inst.state.velDirAngle = velDirAngle
		inst.state.velocity = velocity
		inst.state.drift = drift
		inst.state.onGround = data.OnGround
		inst.state.driftTier = driftTier
		-- Effect-sync BOOLS (server-set -> replicate globally on change). DEBUG GATE:
		-- Kart_ReplicateAttrs=false skips them. These rarely flip, so cheap.
		if flags.Kart_ReplicateAttrs ~= false then
			setIfChanged(inst, "Drifting", drift)
			setIfChanged(inst, "OnGround", data.OnGround)
			setIfChanged(inst, "BoostActive", boostActive)
			-- data.Ramming is IGNORED. The battering ram makes the VICTIM's client fling itself, so a
			-- client-declared flag was a free permanent ram; AbilityService now stamps RamUntil when a
			-- cast actually earns one. The packet field stays in the Blink schema (removing it means
			-- regenerating both sides) and is simply not read. See docs/anticheat.md.
			-- NOTE: DriftTier is NOT a SetAttribute anymore -- it rides the culled pose broadcast below.
		end
		-- Speed is NO LONGER replicated: it churned nearly every tick under accel, GLOBALLY + RELIABLY
		-- (not match-culled) -- it was the dominant recv. Server readers use inst.state.velocity via
		-- KartRegistry; ability code uses Karts.getSpeed; clients publish it as a LOCAL attr from the
		-- derived velocity (Own/RemoteKartView). DEFAULT-OFF rollback gate: Kart_ReplicateSpeed=true
		-- restores the global write.
		if flags.Kart_ReplicateSpeed == true then
			setIfChanged(inst, "Speed", math.round(velocity))
		end

		-- Enqueue this pose; PoseBatcher flushes ONE packed KartPoseBatch per match layer at the
		-- rebroadcast rate (decoupled from this upload). Culling happens at flush (by matchId);
		-- self-exclusion is moot -- the shared batch's own slot is dropped client-side. Gates:
		-- Kart_PoseBroadcast (master) + Kart_PoseFreeRoam / Kart_PoseMatch (per-slice pinpoint).
		local matchId = inst.matchId or ""
		-- isMatch, so training is gated as the free roam it is. On `== ""` it took the match arm, and
		-- arming Kart_PoseMatch=false to debug a race would silently freeze the training area too.
		local sliceGate = if MatchLayer.isMatch(matchId) then flags.Kart_PoseMatch else flags.Kart_PoseFreeRoam
		if flags.Kart_PoseBroadcast ~= false and sliceGate ~= false then
			local px, py, pz = MathUtil.encodePoseOffset(position, inst.poseOrigin)
			-- Velocity rides the broadcast unvalidated: PoseGuard bounds POSITION, which is what buys
			-- laps and hits, and a spoofed velocity can only mislead the cosmetic layer + an
			-- interpolation tangent that RemoteKartView clamps anyway. Guard NaN, since the decoder
			-- would quantize it into a garbage i16 rather than reject it.
			local wv = worldVel
			if wv.X ~= wv.X or wv.Y ~= wv.Y or wv.Z ~= wv.Z then
				wv = Vector3.zero
			end
			local vx, vy, vz = MathUtil.encodePoseVel(wv)
			-- Collision is an EVENT, and the driver now uploads faster than the batcher flushes -- so
			-- this pose may overwrite one carrying a hit that never went out. Carry the flag forward
			-- while the entry holding it is still pending, exactly as the bot path does; everything
			-- else here is state, where latest-wins is right.
			local collided = collidedBool == true
				or (inst.poseCollidePending == true and PoseBatcher.isPending(matchId, inst.poseSlot))
			inst.poseCollidePending = collided
			PoseBatcher.enqueue(matchId, {
				slot = inst.poseSlot,
				px = px,
				py = py,
				pz = pz,
				vx = vx,
				vy = vy,
				vz = vz,
				yaw = yaw,
				collided = collided,
				driftTier = driftTier,
				-- Cosmetic state rides the pose it decorates (see PoseBatcher's Flags note): the
				-- attributes above are gated by Kart_ReplicateAttrs, and remote karts must not lose
				-- their flames and flips because a debug gate was left off.
				drift = drift,
				onGround = data.OnGround == true,
				boost = boostActive,
				recvT = sampleT,
			})
		end
		-- Garage stat sheet (distance / top speed / drift + air time / bumps). In-memory arithmetic only
		-- — ItemStatsService batches the profile write — but it IS on the per-packet driver path (the
		-- sim rate, 60Hz), so keep it to a single call and never add a profile read here. Everything it
		-- credits is dt-weighted, so the rate change costs it nothing.
		ItemStats.drive(player, inst.kartId, velocity, collidedBool == true, drift, data.OnGround == true)
		if collidedBool and flags.Kart_CollisionLog == true then
			Log.printf("[CollisionFX/Server] broadcast collided=true for ownerId=%d", player.UserId)
		end
	end)

	kartCoinDeltaRemote.OnServerEvent:Connect(function(player, delta)
		if not ctx.DEBUG_COIN_REMOTE_ENABLED then return end
		local limit = coinLimits[player]
		if not limit then
			limit = RateLimit.New(ctx.COIN_RATE)
			coinLimits[player] = limit
		end
		if not limit:CheckRate(player) then return end

		local inst = ctx.karts[player]
		if not inst then return end
		if delta ~= 1 and delta ~= -1 then return end
		ctx.applyCoinDelta(inst, delta)
	end)

	kartUnstuckRequestRemote.OnServerEvent:Connect(function(player, _request)
		local limit = unstuckLimits[player]
		if not limit then
			limit = RateLimit.New(ctx.UNSTUCK_RATE)
			unstuckLimits[player] = limit
		end
		if not limit:CheckRate(player) then return end

		local inst = ctx.karts[player]
		if not inst then
			ctx.Unstuck.sendResult(player, false, "NotDriving", 0)
			return
		end
		if not ctx.isDriverMounted(player, inst) then
			ctx.Unstuck.sendResult(player, false, "NotDriving", 0)
			return
		end

		-- Player-keyed, not inst-keyed: a kart rebuild (death, fall rescue) used to hand back a fresh
		-- inst with no lastUnstuckAt, which is what made suicide a cooldown-free unstuck.
		local cooldownRemaining = ctx.recoveryRemaining(player)
		if cooldownRemaining > 0 then
			ctx.Unstuck.sendResult(player, false, "Cooldown", cooldownRemaining)
			return
		end

		-- inst.state is already the authoritative live pose (the driver's stream keeps it current),
		-- so findSafePosition works off it directly -- no need to read back the (no-longer-written)
		-- Body. The driver's OwnKartView rebootstraps from the Snap* attrs when UnstuckTick changes.
		ctx.rebuildServerCastFilters(inst)

		local position, groundNormal, groundInstance, failureReason = ctx.Unstuck.findSafePosition(inst, Wallcast)
		if not position then
			ctx.Unstuck.sendResult(player, false, failureReason or "UnsafePosition", 0)
			return
		end

		ctx.Unstuck.resetKartAt(inst, position, groundNormal, groundInstance)
		-- Push the new pose via the Snap* attrs so spectators retarget immediately.
		inst.kartModel:SetAttribute("SnapPosition", inst.state.position)
		inst.kartModel:SetAttribute("SnapYaw", inst.state.yaw)
		inst.kartModel:SetAttribute("SnapVelocity", Vector3.zero)
		-- Synced server clock so spectators compute a correct time-since-snapshot
		-- (os.clock() is per-process, not shared).
		inst.kartModel:SetAttribute("SnapTimestamp", workspace:GetServerTimeNow())
		inst.kartModel:SetAttribute("UnstuckTick", (inst.kartModel:GetAttribute("UnstuckTick") or 0) + 1)
		ctx.stampRecovery(player)

		ctx.Unstuck.sendResult(player, true, "Ok", 0)
	end)

	-- KartSetTeam: dev/test path to flip a player's team. Whitelist legal values
	-- so a bad client can't write arbitrary strings into the profile.
	local LEGAL_TEAMS = { Red = true, Blue = true, FFA = true }
	kartSetTeamRemote.OnServerEvent:Connect(function(player, teamId)
		if typeof(teamId) ~= "string" or not LEGAL_TEAMS[teamId] then return end
		ctx.DataService:Set(player, "TeamId", teamId)
		local inst = ctx.karts[player]
		if inst and inst.kartModel then
			inst.kartModel:SetAttribute("TeamId", teamId)
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		ctx.destroyKart(player)
		ctx.CollisionGroups.unbindCharacterCollision(player)
		local cl = coinLimits[player]
		if cl then cl:Destroy() end
		local ul = unstuckLimits[player]
		if ul then ul:Destroy() end
		local el = equipLimits[player]
		if el then el:Destroy() end
		coinLimits[player] = nil
		unstuckLimits[player] = nil
		equipLimits[player] = nil
	end)
end

return Network
