--@title: BotContact
--[[@description:
	Kart-vs-kart contact for bots — the server-side counterpart of the client's RemoteContactProvider.

	A player's client predicts contact against every kart around it, which is how a player feels a bump.
	A bot has no client, and its server `world` shipped with no `getKartContact` at all, so KartContact
	never ran for it: bots were pushed by nobody and drove straight through players and each other.
	That is what this fixes.

	It cannot work the way the client's does. The server does not move a kart's Body (see
	KartService/Net/Inbound), so a physical overlap query here finds probes frozen at their spawn pose —
	useless. Instead the neighbour list is built from the AUTHORITATIVE state every kart already
	publishes to KartRegistry (a driver's from their pose stream, a bot's from its own sim), and
	`preTickContacts` is handed to KartContact directly so it never runs a spatial query.

	Contact is resolved FLAT IN XZ by KartContact, so whether the two hulls overlap in Y is a question
	this file has to answer -- symmetrically, and by the same rule the client uses, or the two sides
	fight over the same bump. See the vertical gate in capture().

	`peers` is refreshed once per Heartbeat (membership changes at spawn/despawn rates); the contact
	tables are rebuilt per bot per fixed step, off live state references.

	Pure helper: no Init/Start. BotDriver owns the peer list and calls it. ]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Kart = ReplicatedStorage.Scripts.Kart
local KartConfigs = require(Kart.Config.KartConfigs)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local Karts = require(ReplicatedStorage.Scripts.Abilities.Util.Karts)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)

local BotContact = {}

-- Broad phase. A kart is ~10 studs long and the resolver only cares about overlap, so this only has
-- to cover a step of closing speed plus both hulls -- generous, and the list it filters is one match.
local NEAR_STUDS = 40
-- HOW STALE A HUMAN IS. A bot's own state is this tick's; a driver's is whatever their last pose
-- packet said, sampled on their machine one network trip ago. Comparing the two directly is why a
-- bump against a bot felt soft and late: the bot was resolving against where the player USED to be,
-- while the player's client resolved against a bot it was already predicting forward.
--
-- So a human peer is carried forward by the age of their pose along their own travel direction. That
-- puts both sides of the contact in the same instant. Capped, because a hitched or lagging client
-- must never be extrapolated into a phantom that rams people from nowhere.
-- 0.2 carried a racing human ~28 studs along a line they may already have turned off: a bot bumped air.
local MAX_LEAD_SECONDS = 0.1

export type Peer = { inst: any, model: Model, probe: BasePart }

-- Every registered kart on `layer` except `exclude`, with the probe part KartContact keys contact
-- info by. Rebuilt on the Heartbeat, not per tick: this walks a folder and hits the registry.
-- Deliberately UNFILTERED: BotPilot steers around this same list whatever BotConfig.BotContact says,
-- so who may PUSH is decided in capture() rather than by leaving a kart out of the list entirely.
function BotContact.peers(layer: string, exclude: any?): { Peer }
	local out: { Peer } = {}
	local kf = MatchScene.kartsFolder(layer)
	if not kf then
		return out
	end
	for _, m in kf:GetChildren() do
		if not m:IsA("Model") then
			continue
		end
		local inst = KartRegistry.instByModel(m)
		if not inst or inst == exclude or not inst.state or not inst.stats then
			continue
		end
		local probe = inst.overlapProbe
		if probe and probe.Parent then
			table.insert(out, { inst = inst, model = m, probe = probe })
		end
	end
	return out
end

-- Flat world velocity of a kart from its sim state. The resolver only uses X/Z (contact is resolved
-- in the plane), so the vertical term is deliberately absent.
local function flatVelocity(state: any): Vector3
	local a = state.velDirAngle or state.yaw or 0
	local v = state.velocity or 0
	return Vector3.new(-math.cos(a) * v, 0, math.sin(a) * v)
end

-- Where this peer is NOW, as best the server can say. Exact for a bot (simulated this tick); for a
-- driver, their last pose carried forward by its age along their own velocity.
local function livePosition(peer: Peer, vel: Vector3, now: number): Vector3
	local state = peer.inst.state
	if (peer.inst.ownerUserId or 0) < 0 then
		return state.position
	end
	local sampledAt = KartRegistry.lastPoseAt(peer.inst)
	if not sampledAt then
		return state.position
	end
	local age = math.clamp(now - sampledAt, 0, MAX_LEAD_SECONDS)
	if age <= 0 then
		return state.position
	end
	return state.position + vel * age
end

-- Inside an ability's no-collide window. A pair BOTH in one ghosts through each other.
function BotContact.ghosting(model: Model, now: number): boolean
	local until_ = model:GetAttribute("Effect_NoCollide_Until")
	return typeof(until_) == "number" and now <= until_
end

-- Fill `hits` + `infoByProbe` with the peers close enough to matter to a kart at `position`, then
-- hand back the two things Tick.run wants on `world`. Both tables are the caller's and reused, so a
-- 60Hz step allocates nothing.
function BotContact.capture(
	selfInst: any,
	peers: { Peer },
	hits: { BasePart },
	infoByProbe: { [BasePart]: any },
	now: number,
	selfGhosting: boolean,
	mode: string
)
	table.clear(hits)
	table.clear(infoByProbe)
	-- KartHealthConfig.NoContactAttr: hidden while its wreck or physical roll plays out.
	local selfHidden = selfInst.kartModel and selfInst.kartModel:GetAttribute("NoContactUntil")
	if typeof(selfHidden) == "number" and now <= selfHidden then
		return
	end
	-- KartGhostService: a ghosted kart touches nobody and nobody touches it.
	if selfInst.kartModel and selfInst.kartModel:GetAttribute("Ghosted") == true then
		return
	end
	local selfState = selfInst.state
	local selfStats = selfInst.stats
	local position = selfState.position
	local selfScale = if typeof(selfState.hitboxScale) == "number" then selfState.hitboxScale else 1
	local selfLevUntil = selfInst.kartModel and selfInst.kartModel:GetAttribute("Effect_Levitate_Until")
	local selfLevitating = typeof(selfLevUntil) == "number" and now <= selfLevUntil
	local vScale = selfStats.KartHitboxScale or 1.0
	local selfIsBot = (selfInst.ownerUserId or 0) < 0
	for _, peer in peers do
		local model = peer.model
		if not (model.Parent and peer.probe.Parent) then
			continue
		end
		-- Who is allowed to push THIS kart, per BotConfig.BotContact. The list itself carries everyone
		-- because the pilot's avoidance reads it too.
		local peerIsBot = (peer.inst.ownerUserId or 0) < 0
		if mode == "players" and peerIsBot then
			continue
		elseif mode == "bots" and not (selfIsBot and peerIsBot) then
			continue
		end
		-- Held on the start line: don't push off it, or a packed grid jitters itself apart during the
		-- countdown. Same rule the client's provider applies.
		if model:GetAttribute("Parked") == true then
			continue
		end
		if model:GetAttribute("Ghosted") == true then
			continue
		end
		local peerHidden = model:GetAttribute("NoContactUntil")
		if typeof(peerHidden) == "number" and now <= peerHidden then
			continue
		end
		-- Both sides inside an ability's no-collide window: ghost through each other. One side alone is
		-- not enough -- the effect is a pass for the pair, matching the client's provider.
		if selfGhosting and BotContact.ghosting(model, now) then
			continue
		end
		local state = peer.inst.state
		local vel = flatVelocity(state)
		local here = livePosition(peer, vel, now)
		local d = here - position
		if d.X * d.X + d.Z * d.Z > NEAR_STUDS * NEAR_STUDS then
			continue
		end
		local stats = peer.inst.stats
		local scale = if typeof(state.hitboxScale) == "number" then state.hitboxScale else 1
		local levUntil = model:GetAttribute("Effect_Levitate_Until")
		local peerLevitating = typeof(levUntil) == "number" and now <= levUntil
		-- DO THE TWO HULLS ACTUALLY OVERLAP IN Y? Contact resolves flat in XZ (the resolver discards Y),
		-- so without this a kart in the air shares the footprint of one driving underneath it.
		--
		-- This used to read the PEER's `state.onGround`, which asked the wrong question twice over: it
		-- never considered whether the BOT ITSELF was airborne, so a bot sailing over a player still
		-- resolved the contact and got shoved mid-flight; and it disagreed with the client, whose
		-- RemoteContactProvider has always done a real Y-overlap test. Server and client resolving the
		-- same pair by different rules is how a bump ends up fought over.
		--
		-- Symmetric and height-based, matching the client exactly: karts LEVEL with each other (side by
		-- side off a ramp) still collide, and anything lifted clear -- jump, ramp, fling, balloon -- does
		-- not. Peer half-height comes from its own stats (KartHalfHeight is measured off the model bbox),
		-- which is the server-side equivalent of the client's remote bbox measurement.
		local vGap = math.abs((here.Y + stats.KartCenter.Y) - (position.Y + selfStats.KartCenter.Y))
		local vOverlap = vGap <= (selfStats.KartHalfHeight * selfScale + stats.KartHalfHeight * scale) * vScale
		table.insert(hits, peer.probe)
		infoByProbe[peer.probe] = {
			position = here,
			yaw = state.yaw,
			velocity = vel,
			mass = stats.Mass * KartConfigs.massScaleFor(scale),
			-- A levitated kart (UFO tractor beam) eases back down to BaseY on release, so it stays gated
			-- by the effect window rather than by height alone -- dropping under the threshold mid-ease
			-- must not re-enable bumping before the effect is over.
			grounded = vOverlap and not (selfLevitating or peerLevitating),
			halfLength = stats.KartHalfLength * scale,
			halfWidth = stats.KartHalfWidth * scale,
			centerLocal = stats.KartCenter,
			ramming = state.ramUntil ~= nil and now < state.ramUntil,
		}
	end
end

-- Every peer inside `range` as the entries Kart/Sim/Step/Slipstream reads. Ghosts are kept: they still
-- leave a pocket on the client. `pool` holds one reused entry per peer, so a warm step allocates nothing.
function BotContact.nearby(selfInst: any, peers: { Peer }, out: { any }, pool: { [any]: any }, range: number, now: number)
	table.clear(out)
	local position = selfInst.state.position
	local rangeSq = range * range
	for _, peer in peers do
		if not (peer.model.Parent and peer.probe.Parent) then
			continue
		end
		local vel = flatVelocity(peer.inst.state)
		local here = livePosition(peer, vel, now)
		local d = here - position
		if d.X * d.X + d.Z * d.Z > rangeSq then
			continue
		end
		local entry = pool[peer.inst]
		if not entry then
			entry = {}
			pool[peer.inst] = entry
		end
		entry.position = here
		entry.drawnPosition = here
		entry.velocity = vel
		entry.source = peer.inst
		entry.ally = Karts.areAllies(selfInst.kartModel, peer.model)
		local scale = peer.inst.state.hitboxScale
		entry.halfLength = peer.inst.stats.KartHalfLength * (if typeof(scale) == "number" then scale else 1)
		table.insert(out, entry)
	end
end

return BotContact
