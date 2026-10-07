--@title: BotDriver
--[[@description:
	Race bots driven by the REAL kart system. A bot is a real kart instance (KartService:SpawnBotKart
	→ the same rig players get: clone/weld/collision/probe + Tick state/world/stats), with NO Player.
	The server runs the authoritative kart sim `Tick.run` for each bot every fixed step with synthetic
	AI input from BotPilot (racing line, corner speeds, drifting, reaction lag, mistakes). The pose is
	written to Body and streamed via KartPoseBroadcast so every client renders it through the normal
	RemoteKartView — bots accelerate, corner, drift, follow terrain and bounce off walls like a human
	driver. Bots live on a match layer (MatchId) in that match's scene.

	A race bot is meant to read as a PLAYER, not a bot: BotPersona rolls it a username, display name,
	kart, kart skin and skill tier, DummyRider seats a real R15 in it, and the names are stamped as
	BotLabel / BotUser — the only channel any client reads a bot's name from. Nothing on the client
	says "Bot" any more; the tell that remains is the skill tier it drives at.

	Each match runs on its own arena instance, so its checkpoints + road path are passed in (kept per
	layer); the loaded single CurrentMap / a circle is only a fallback when none are given.

	Two entry points:
	  • spawnMatch(layer, count, base, checkpoints, roadPath?)  — bot-only isolation match; bots drive now.
	  • spawnOnPads(layer, pads, from, n, lock, checkpoints, teamIds?, roadPath?) — fill a real Match's
	      start grid; spawn `lock`ed (parked on the line) until release(layer) at GO. teamIds[i] sets bot
	      i's TeamId (else "FFA"), so formatted matches (2v2 …) split into teams on the scoreboard.
	Self-contained; MatchDebug / Match drive it. Match reads roster(layer) to put bots in its lap
	tracker and its teams, which is what makes a bot side actually SCORE.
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
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)
local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local Log = require(ReplicatedStorage.Scripts.Log)

local KartService = require(ServerScriptService.Services.KartService.Main)
local Import = require(script:FindFirstAncestor("Services").Import)
local MapService = Import("MapService")
local PoseBatcher = require(ServerScriptService.Services.KartService.Net.Broadcast.PoseBatcher)
local PoseRelevance = require(ServerScriptService.Services.KartService.Net.Broadcast.PoseRelevance)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)
local RoadPath = Import("Scripts/RoadPath")
local RoundConfig = require(ReplicatedStorage.Config.RoundConfig)
local BotConfig = require(ReplicatedStorage.Config.BotConfig)
local KartGhostConfig = require(ReplicatedStorage.Config.KartGhostConfig)
local KartHealthConfig = require(ReplicatedStorage.Config.KartHealthConfig)
local BotPersona = require(script.Parent.BotPersona)
local BotIdentity = require(script.Parent.BotIdentity)
local BotPilot = require(script.Parent.BotPilot)
local BotGovernor = require(script.Parent.BotGovernor)
local BotContact = require(script.Parent.BotContact)
local BotHazards = require(script.Parent.BotHazards)
local DummyRider = Import("DummyRider")

local BotDriver = {}

-- Tuning. How a bot DRIVES lives in BotPilot + Config/BotConfig; what's left here is the rig.
-- Sim catch-up cap per Heartbeat. HALF the client's (OwnKartView runs 4): a player's own kart must
-- stay in step with a server clock whatever their framerate did, but a hitching SERVER catching up 4
-- full steps for every bot on the grid multiplies the hitch by the thing that caused it. Dropping to
-- 2 costs a bot a few studs of position after a spike and nobody a frame of input.
-- 2 also means the sim can absorb sustained ~30fps frames before it starts dropping sim time; below
-- that a bot genuinely moves slower rather than merely looking odd, which is the right sacrifice.
local MAX_TICKS_PER_FRAME = 2
-- NO PER-BOT SEND THROTTLE. A bot enqueues its freshest pose every frame it stepped and PoseBatcher's
-- flush (latest-wins per slot) is what sets the wire rate. A second throttle on top used to sit here
-- at the profile's poseHz, and two independent rate limiters BEAT: whichever pose happened to be
-- pending when the flush came round was sometimes one frame old and sometimes two, so the delivered
-- stream had a ragged cadence that no amount of client smoothing can undo. Enqueuing every frame
-- costs nothing extra on the wire (the flush drops all but the newest) and makes every batch carry
-- the newest pose that exists.
-- How far under the NEAREST ROAD NODE a bot has to be to count as fallen. Measured against the node
-- it is on rather than one plane per map: Underwater's road spans 169 studs of height and its
-- seabed sits ~400 under the lowest road, so a single plane is either above track a bot legally
-- drives (constant false rescues) or below the scenery a fallen bot lands on (never rescued).
local FALL_BELOW_NODE = 150
local ROAD_SAMPLE_TICKS = 15 -- fixed steps between grounded-pose samples (see Bot.lastRoadCF)
-- ...and how long a racing bot may make no progress ALONG THE CHAIN before it is set back on it: the
-- wedge test below only catches a kart that has STOPPED, and one circling a corner is at full speed.
local NO_PROGRESS_TICKS = 60 * 6
-- ...and how many nodes PAST the stall it is put back, so a corner it cannot drive is not a loop.
local NO_PROGRESS_ADVANCE = 4
-- workspace.Kart_BotSteerLog = true traces ONE bot's steering at 10Hz (see stepBot); the owner id is
-- latched so the trace follows one kart instead of interleaving the field.
local steerLogFor: number? = nil
local AVATAR_LOG_ATTR = "Kart_AvatarLog"
local avatarLogOn = workspace:GetAttribute(AVATAR_LOG_ATTR) == true
workspace:GetAttributeChangedSignal(AVATAR_LOG_ATTR):Connect(function()
	avatarLogOn = workspace:GetAttribute(AVATAR_LOG_ATTR) == true
end)
local STEER_LOG_ATTR = "Kart_BotSteerLog"
local steerLogOn = workspace:GetAttribute(STEER_LOG_ATTR) == true
workspace:GetAttributeChangedSignal(STEER_LOG_ATTR):Connect(function()
	steerLogOn = workspace:GetAttribute(STEER_LOG_ATTR) == true
	steerLogFor = nil -- re-latch onto whoever is racing when it is switched back on
end)
local STUCK_TICKS = 60 -- fixed steps (~1s) nose-in-a-wall before we reverse to peel off (no teleport)
-- WEDGED ON THE SAME THING AGAIN. Reversing clears a wall, because a wall is something you back along.
-- It does not clear a POST: the reverse backs the kart off it and the pilot's own aim -- which still
-- points at the racing line straight through it -- drives it back on, at which point the bot has a
-- pillar for the rest of the race. Cycles this close together are the same obstacle; the escape steer
-- flips side each time, and after WEDGE_GIVE_UP tries the bot is put back on the road instead.
local WEDGE_MEMORY = 4 -- seconds within which a fresh wedge counts as the same one
local WEDGE_GIVE_UP = 3
-- A bomb (OznInvasionService) is answered with a flinch, not a solve: studs of line held away from
-- one, for how long, and how far ahead a bot bothers to look for it.
local BOMB_SHY_STUDS = 11
local BOMB_SHY_SECONDS = 1.3
local BOMB_SHY_REACH = 95
local BOMB_SHY_HEIGHT = 60

local FALL_BELOW = 150 -- studs under the track before a genuinely-fallen bot is set back on its pad
-- OFF THE ROAD, which a fall plane cannot see. A plane only ever asks HOW LOW, and on a map whose
-- scenery sits just under the track it never fires: Underwater's seabed is ~26 studs below the lowest
-- road node, so a bot that missed a corner into the water landed, stayed GROUNDED, and drove around
-- down there for the rest of the race -- while the grounded sampler below quietly re-anchored its own
-- recovery to the seabed, so even the plane could not have saved it. Distance from the node it is
-- tracking answers it instead: half a node span plus a road's width of slack, so a 19-stud map and a
-- 75-stud one both get the same margin.
-- The DROP is the test that does the work, and it is measured: 90 studs off the road at Underwater's
-- danger nodes the seabed sits 68 to 229 studs down, while half a span of the steepest authored
-- gradient only accounts for ~17. The lateral test is the loose backstop -- deliberately wider than
-- any road on the roster, because the start pad is wider still and a bot on it must never trip this.
local OFF_ROAD_SLACK = 110 -- studs either side of the road centre that still count as on it
local OFF_ROAD_DROP = 45 -- ...or this far under its own node, whichever it breaks first
local OFF_ROAD_TICKS = 90 -- fixed steps (~1.5s) out there before it is put back
-- Seconds between one bot's rider being built and the next's. Spreads the avatar work over frames
-- instead of stacking a whole grid's worth onto one.
local RIDER_STAGGER = 0.12
-- Bend (radians over BotPilot's lookahead) above which a bot holds its ability rather than spending
-- it into a corner, and how long it waits before asking again.
local CAST_MAX_BEND = 0.30
local CAST_CORNER_RETRY = 0.8

local function rollRange(range: NumberRange): number
	return range.Min + math.random() * (range.Max - range.Min)
end

-- The drift bonus this kart's driver would be carrying. A bot never drifts, so without this it races
-- a straight a dozen studs/s down on anyone who does -- see BotConfig.DriftMatchTier.
local function driftMatchFor(stats: any): number
	local tier = BotConfig.DriftMatchTier or -1
	if type(stats) ~= "table" or tier < 0 then
		return 0
	end
	local flat = tonumber(stats.DriftTopSpeedBonus) or 0
	local perTier = tonumber(stats.DriftTopSpeedBonusPerTier) or 0
	return math.max(flat + perTier * tier, 0)
end
-- PARKED DUMMY REST. A training dummy runs the same full sim step a racer does -- surface raycasts,
-- wall casts, the lot -- to hold a pose it never leaves. After this many settled steps it stops
-- stepping and is only woken by a shove or an effect, which is most of what a lobby's bots cost.
local REST_AFTER_TICKS = 45
-- ...but still step occasionally while resting, so ground-snap keeps it honest if the floor moves.
local REST_KEEPALIVE = 30
-- The neutral input every parked dummy steps on (see stepBot).
local DUMMY_INPUT = { tick = 0, steer = 0, throttle = false, brake = false, drift = false, slow = false }
-- A shove has to stay a shove. Tick eases velDirAngle back onto the kart's yaw every step, and a
-- locked dummy never steers -- so without holding the hit direction, a ram from any angle turns into
-- travel along the dummy's own nose, and with no brake in DUMMY_INPUT it coasts off across the
-- training area looking like it drove away by itself.
local DUMMY_SHOVE_TAU = 0.4 -- seconds; ~15 studs of slide from a full-speed ram, then it settles
local DUMMY_STOP_SPEED = 2 -- studs/sec under which a shoved dummy is simply parked

type Bot = {
	inst: any,
	layer: string,
	ownerId: number,
	kartId: string,
	teamId: string,
	-- THE RACK, boost/assist/fun (BotConfig.KitRoles). Each carries its OWN readiness, because three
	-- abilities sharing one timer means the two with shorter cooldowns wait on the longest.
	-- `targeted` = needs a victim; cast only with an enemy in range.
	abilities: { { id: string, targeted: boolean, range: number, readyAt: number } },
	abilityId: string?, -- rack slot 1: what the spectator row leads with
	targeted: boolean, -- slot 1's, kept so nothing that reads it has to learn about the rack
	persona: BotPersona.Persona?, -- nil for training dummies, which are scenery, not racers
	mind: BotPilot.Mind?,
	-- Pacing (BotGovernor). `gapJitter` is this bot's fixed scatter on where it wants to sit relative
	-- to the player, rolled once so it holds station instead of hunting.
	gapJitter: number,
	governed: boolean, -- a standings poll has reached it; until then it drives its own tier
	paceAlly: boolean,
	tick: number,
	seq: number,
	nextCast: number,
	castOffset: number, -- this bot's fixed place in the field's cast order (BotConfig.CastStagger)
	stuck: number,
	posesSent: number, -- poses enqueued since the last steer-trace line (Kart_BotSteerLog)
	-- No-progress watchdog: the chain index last seen advancing, and the sim tick it did.
	progressIdx: number,
	progressTick: number,
	locked: boolean,
	-- Measured d(chassis Y)/dt from the last sim tick, for the pose stream's world velocity.
	vertRate: number?,
	-- The kart's rubber-band attributes (Round/Catchup), mirrored here off AttributeChanged. Read every
	-- frame by stepBot and written quantized and rarely, which is the whole reason they are not polled.
	catchupBonus: number,
	catchupAccel: number,
	-- Studs/s this bot is paid for never drifting (BotConfig.DriftMatchTier), off its own kart's drift
	-- numbers. Constant for the bot's life, so it is measured once here rather than per frame.
	driftMatch: number,
	-- The pose entry handed to PoseBatcher, reused. The batcher keys pending entries by slot and
	-- overwrites (latest-wins), so the newest values in ONE table are exactly what it wants -- and the
	-- alternative is a fresh table per bot per frame.
	poseEntry: PoseBatcher.Entry,
	-- Kart-vs-kart contact scratch, reused every step (see BotContact): the peers this bot may touch,
	-- and the two tables Tick.run reads them through.
	peers: { BotContact.Peer },
	contactHits: { BasePart },
	contactInfo: { [BasePart]: any },
	getContact: ((BasePart) -> any)?, -- built once per bot; a per-tick closure would allocate at 60Hz
	-- Slipstream scratch (BotContact.nearby): the karts in draft reach and one reused entry per peer.
	nearby: { any },
	nearbyPool: { [any]: any },
	-- How many Effect_* attributes are stamped on this kart right now. Effects.apply pumps NINETEEN
	-- kinds, each reading two or three attributes, and it ran per bot per tick whether or not the bot
	-- had a single effect on it -- thousands of attribute reads a second for nothing. Counted off one
	-- AttributeChanged connection instead, so the untouched case costs a integer compare.
	restTicks: number, -- parked dummies only: consecutive settled steps (see REST_AFTER_TICKS)
	slept: boolean, -- last step was skipped (a rested dummy): nothing moved, so skip the write too
	-- Last values written to the replicated cosmetic attributes. SetAttribute is a C-boundary call per
	-- name per bot per frame whether or not the value moved, and for a bot these three barely ever
	-- move (drift is now always false). Compared in Lua first; the call only happens on a change.
	attrDrift: boolean?,
	attrGround: boolean?,
	attrBoost: boolean?,
	effectCount: number,
	effectAttrs: { [string]: boolean },
	effectConn: RBXScriptConnection?,
	slipUntil: number?, -- Effect_Slip_Until, cached off effectConn
	blindSteer: number,
	blindReadAt: number,
	spawnCF: CFrame?, -- start pose; the fallback when there is no track to put a fallen bot back on
	-- Last pose sampled while grounded. The fall recovery searches the road path from HERE, not
	-- from where the bot ended up, so a fling forward can't pay it the track it skipped.
	lastRoadCF: CFrame?,
	-- ...and the node index that pose was on. The recovery follows the CHAIN from here rather than
	-- asking which node is nearest: nearest is an XZ question, and on a track that runs back alongside
	-- itself (Underwater) it hands back a leg from most of a lap ahead. Same rule as the player
	-- rescue's anchor -- see KartService noteRoadNode.
	lastRoadIdx: number?,
	offRoad: number, -- consecutive fixed steps spent away from the road (OFF_ROAD_TICKS)
	wedges: number, -- unwedge attempts against what looks like the same obstacle (WEDGE_MEMORY)
	wedgeAt: number?, -- os.clock of the last one, so a bot that got away starts over
	fellOnce: boolean?, -- has the fall recovery already been logged for this bot
	home: CFrame?, -- set for permanently-parked training dummies; resetDummy snaps back to it
	pushAngle: number?, -- direction a dummy was last shoved in, held until it settles (see stepBot)
	lastBcastPos: Vector3?, -- dummies only: last streamed pose, to stream just while moving
	lastBcastYaw: number?,
	ghostWp: number?, -- ghost tier: index of the waypoint currently driven toward
	simEvery: number?, -- 2 = half-rate sim (stats.FixedDt doubled to match); nil/1 = every step
	steppedNow: boolean?, -- ran a sim step this Heartbeat, so its pose stamp is honest to publish
}

local bots: { Bot } = {}
local conn: RBXScriptConnection? = nil
local abilityServiceRef: any = nil -- set in ensureRunning; used to relay bot cast anims
local accumulator = 0
local stepIndex = 0 -- global fixed-step counter, phase base for half-rate bots
local frameCount = 0
local PEERS_REBUILD_EVERY = 4
-- Per-match arena: each layer runs on its own map instance, so waypoints/fall plane are keyed by layer.
local waypointsByLayer: { [string]: { Vector3 } } = {}
local nodePathByLayer: { [string]: RoadPath.Path } = {}
local fallYByLayer: { [string]: number } = {}
-- The map instance's own rescue plane (KillPlane, else its bounding box), as handed to KartService
-- for the players on this layer. Bots are caught no later than a player would be.
local mapFallYByLayer: { [string]: number } = {}
-- Per-layer "the race is live" gate for bot ability casts: true from release() (GO) until the race ends
-- (stopCasting). Bots keep driving/posing for the podium, but stop casting the instant the race is over.
local castLiveByLayer: { [string]: boolean } = {}
-- Abilities the bots on a layer may not cast YET, as a set of ids. The tutorial arms this so a player
-- being taught the boost is not also being dragged backwards by a magnet — two lessons at once teaches
-- neither. It gates the bots' OWN cast loop only: a forceActivate (the shield lesson's staged magnet,
-- an admin cast) is a different path and deliberately still lands.
local withheldByLayer: { [string]: { [string]: boolean } } = {}
-- The whole-field version of the above, for a round that must have no incoming at all (the tutorial's
-- first). Separate from castLiveByLayer so it never fights the GO gate that arms each round.
local mutedByLayer: { [string]: boolean } = {}
-- Pacing profile per layer, from the match's mode (Config/BotConfig.Profiles). The beginners mode
-- runs the tight leash; everything else gets the loose one.
local profileByLayer: { [string]: BotConfig.Profile } = {}
-- The 0..1 rating (BotSkill) the tiers on this layer are drawn around. nil = roll them flat, which is
-- what a bot-only sim and a pinned roster get.
local skillByLayer: { [string]: number? } = {}
-- BotSkill.strongKitUnlocked for this layer's humans; nil = no humans, so nothing is withheld.
local strongByLayer: { [string]: boolean? } = {}
-- Abilities the ranked ban vote took out of this layer's race. Applied when a bot is built rather
-- than when it is rolled: its persona may have been reserved a whole map vote before the ban existed.
local bansByLayer: { [string]: { string }? } = {}
-- Personas rolled BEFORE the grid exists, in spawn order — see BotDriver.reserveGrid. addBot takes
-- from here first, so the names that voted on the map are the names that turn up to race it.
local reservedByLayer: { [string]: { BotPersona.Persona } } = {}
-- The profile a CONCEDING layer paces off instead (see BotDriver.concede) — the mode's own, with its
-- `overtime` band folded in. Built once when the band is raised, not per poll.
local concededByLayer: { [string]: BotConfig.Profile } = {}
local concedeStepByLayer: { [string]: number } = {}
-- ...and the profile a layer paces off while the reference human is proving fast (BotGovernor's
-- pressure read). Same shape, rebuilt only when the read moves a step, and always the mode's own
-- profile with a bigger chase folded in -- never a softer one.
local pressedByLayer: { [string]: BotConfig.Profile } = {}
local pressureByLayer: { [string]: BotGovernor.Pressure } = {}
local pressureStepByLayer: { [string]: number } = {}
local pressureLoggedAt: { [string]: number } = {}
local PRESSURE_LOG_PERIOD = 5
local lastPaceAt: { [string]: number } = {}
-- Strikes each human has taken this race (BotPilot strike), reset at GO: the bots ration them together.
local strikeLedgerByLayer: { [string]: BotPilot.StrikeLedger } = {}

local function strikeLedgerFor(layer: string): BotPilot.StrikeLedger
	local ledger = strikeLedgerByLayer[layer]
	if not ledger then
		ledger = {}
		strikeLedgerByLayer[layer] = ledger
	end
	return ledger
end
local ownerCounter = 0
-- Rolling cost of the whole bot loop, so "are the bots what's lagging?" is a measurement rather than
-- a guess (/botperf). Costs one os.clock pair per frame.
-- `peak` is the worst frame since the last reset, and `peakAt`/`peakBots` say WHEN and with how
-- many — a lifetime peak with no context reads identically whether it was the grid spawning once or
-- a stall happening every lap, which is the question this exists to answer.
local perf = { frames = 0, total = 0, peak = 0, peakAt = 0, peakBots = 0, bots = 0, racers = 0 }
local stopIfEmpty: () -> () -- forward decl: the Heartbeat (defined below) prunes + calls it

-- The workspace debug/rollback gates writeBot consults, re-read ONCE per Heartbeat. They were read
-- per bot: six attribute lookups each, so a grid paid dozens of them per frame for six answers that
-- cannot change mid-frame anyway.
local gates = {
	writeBody = false,
	replicateAttrs = true,
	replicateSpeed = false,
	poseBroadcast = true,
	poseDummies = true,
	poseBots = true,
}

local function readNumberAttr(inst: Instance, name: string): number
	local v = inst:GetAttribute(name)
	return if typeof(v) == "number" then v else 0
end

local function readGates()
	gates.writeBody = workspace:GetAttribute("Kart_ServerWriteBody") == true
	gates.replicateAttrs = workspace:GetAttribute("Kart_ReplicateAttrs") ~= false
	gates.replicateSpeed = workspace:GetAttribute("Kart_ReplicateSpeed") == true
	gates.poseBroadcast = workspace:GetAttribute("Kart_PoseBroadcast") ~= false
	gates.poseDummies = workspace:GetAttribute("Kart_PoseDummies") ~= false
	gates.poseBots = workspace:GetAttribute("Kart_PoseBots") ~= false
end

-- The layer's spawn-heading reference + fall plane. Bots STEER off the road path (BotPilot), not by
-- following these — they only give the start grid a down-track facing and set the fall-recover plane.
local function buildWaypoints(base: Vector3, checkpoints: { Vector3 }?): { Vector3 }
	local pts: { Vector3 } = {}
	if checkpoints then
		for _, c in checkpoints do
			table.insert(pts, c)
		end
	end
	-- `checkpoints == nil` means the caller has no map of its own to point at (the bot-only sim), so
	-- the server's current map is the right one to read. A caller that DID pass a list is running on an
	-- arena instance, and borrowing the global map's checkpoints there reads another arena's geometry
	-- at another slot's offset — which lands the fall plane above this arena's track and snaps every
	-- bot back to the grid a few studs after GO.
	if #pts < 2 and checkpoints == nil then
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
	-- THE FALL PLANE comes off the ROAD PATH wherever the map has one: the nodes ARE the track, laid
	-- along it at ground level and in this arena's own space. Checkpoint parts are volumes whose
	-- Position is a centre floating above the road, and on a map that descends after the last one the
	-- lowest of them can sit well above track a bot legitimately drives on — every dip then reads as a
	-- fall and the bot is set back on its start pad. The grid is folded in too, in case the pads sit
	-- below the lowest node.
	local path = nodePathByLayer[layer]
	local source = if path and #path.positions >= 2 then path.positions else wps
	local minY = basePos.Y
	for _, p in source do
		if p.Y < minY then
			minY = p.Y
		end
	end
	fallYByLayer[layer] = minY - FALL_BELOW
end

-- The nearest kart on this bot's layer that isn't on its team, within `range`, and how far off it is.
-- What a targeted ability is aimed at: without it a bot in a 2v2 fires at whoever the ability's own
-- nearest-target pick lands on, which is as often its own partner. The distance comes back because a
-- force-cast skips CanActivate, so this is the ONLY place a bot's reach is checked against the
-- ability's own Range.
local function nearestEnemy(b: Bot, range: number): (number?, number, Vector3?)
	local kf = MatchScene.kartsFolder(b.layer)
	if not kf then
		return nil, math.huge
	end
	local from = b.inst.state.position
	local bestId: number?, bestScore: number, bestDist: number, bestPos: Vector3? = nil, math.huge, math.huge, nil
	local now = workspace:GetServerTimeNow()
	for _, m in kf:GetChildren() do
		if not m:IsA("Model") then
			continue
		end
		local oid = m:GetAttribute("OwnerUserId")
		if typeof(oid) ~= "number" or oid == b.ownerId then
			continue
		end
		-- FFA tags every kart "FFA", so an equal tag only means "same side" in a team match.
		local team = m:GetAttribute("TeamId")
		if b.teamId ~= "FFA" and team == b.teamId then
			continue
		end
		-- Never aim at a kart nothing can touch: a ghost, or one hidden mid-wreck or mid-roll.
		local hidden = m:GetAttribute(KartHealthConfig.NoContactAttr)
		if m:GetAttribute(KartGhostConfig.GhostedAttr) == true or (typeof(hidden) == "number" and hidden > now) then
			continue
		end
		-- The LIVE sim position, never the Body: the server stopped moving Body.CFrame (Net/Inbound), so
		-- it sits on the start pad all race. Measuring against it compared the bot's real position to
		-- everyone's grid slot -- so once the field left the line nothing was ever inside Range and
		-- targeted casts dried up. The Body is the fallback for a kart with no registry entry yet.
		local pos = KartRegistry.positionByModel(m)
		if not pos then
			local body = MatchScene.bodyOf(m)
			pos = body and body.Position
		end
		if not pos then
			continue
		end
		local dist = (pos - from).Magnitude
		-- A human wins a near tie: the player is who a bot is meant to be racing.
		local score = dist * (if oid < 0 then BotConfig.Rivalry.BotTargetPenalty else 1)
		if dist <= range and score < bestScore then
			bestScore, bestId, bestDist, bestPos = score, oid, dist, pos
		end
	end
	return bestId, bestDist, bestPos
end

-- Publish the bot's whole rack (and each ability's own remaining cooldown) on its kart, the only
-- channel a spectator's ability row reads. Lazy Import: AbilityService pulls in Round.LapService, same
-- reason ensureRunning takes it late.
local function stampBotAbility(b: Bot)
	local model = b.inst.kartModel
	if not model or #b.abilities == 0 then
		return
	end
	local now = os.clock()
	local ids, cds = {}, {}
	for i, entry in b.abilities do
		ids[i] = entry.id
		cds[i] = math.max(entry.readyAt - now, 0)
	end
	Import("AbilityService").stampBotLoadout(model, ids, cds)
end

-- This bot's lane, from its spawn order: centre, then alternating sides one step further out each
-- pair. Deterministic, so a tuning run of the tutorial is the same race twice.
local function laneFor(racerIndex: number): number
	local lanes = BotConfig.Lanes
	local slots = math.max(math.floor(lanes.Max / lanes.Step) * 2 + 1, 1)
	local i = racerIndex % slots
	local rank = math.floor(i / 2) + (i % 2)
	local sign = if i % 2 == 1 then 1 else -1
	-- A grid wider than the road has lanes for starts the ladder over, offset by half a lane so the
	-- second pass sits BETWEEN the first's rather than on top of it.
	local wrap = math.floor(racerIndex / slots) * lanes.Step * 0.5
	return math.clamp(sign * rank * lanes.Step + wrap, -lanes.Max, lanes.Max)
end

local function addBot(layer: string, cf: CFrame, locked: boolean, teamId: string?, home: CFrame?, kartIdOverride: string?): Bot?
	ownerCounter += 1
	local ownerId = -(100000 + ownerCounter) -- stable negative id, never a real UserId
	local profile = profileByLayer[layer] or BotConfig.profileFor(nil)
	-- Dummies are scenery on a fixed kart; only a racer gets a persona (name / skin / skill).
	-- A reserved one (rolled at the map vote, so it could vote) is used before a fresh roll.
	local queued = reservedByLayer[layer]
	local persona = if home == nil then (queued and table.remove(queued, 1)) else nil
	if home == nil and not persona then
		persona = BotPersona.roll(profile.tiers, profile.abilities, skillByLayer[layer], strongByLayer[layer])
	end
	-- Spawn order within this layer (pad order): the pinned roster is indexed by it, and so is the lane.
	local racerIndex = 0
	if home == nil then
		for _, other in bots do
			if other.layer == layer and not other.home then
				racerIndex += 1
			end
		end
	end
	-- A pinned roster (the tutorial's) overrides what the roll chose for anything that affects HOW
	-- this bot races.
	if persona and #profile.roster > 0 then
		local spec = profile.roster[racerIndex + 1]
		if spec then
			persona.kartId = spec.kartId or persona.kartId
			-- A pinned rack, or the older single `ability` as a rack of one. Filtered like a rolled kit
			-- is, so a typo in the roster costs that one entry instead of the bot's whole loadout.
			local pinned = spec.abilities or (if spec.ability then { spec.ability } else nil)
			if pinned then
				local kept = BotPersona.filterKit(pinned, profile.abilities)
				if #kept > 0 then
					persona.abilities = kept
					persona.abilityId = kept[1]
				end
			end
			persona.tier = (spec.tier and BotConfig.tierById(spec.tier)) or persona.tier
		end
	end
	local kartId = kartIdOverride or (persona and persona.kartId) or (BotConfig.KartId ~= "" and BotConfig.KartId) or "Kart1"
	local inst = KartService:SpawnBotKart(kartId, cf, {
		OwnerUserId = ownerId,
		MatchId = layer,
		TeamId = teamId or "FFA",
		SimBot = true,
		-- The name every client shows in place of a username (plate, action feed, scoreboard,
		-- spectate). A dummy has no persona and keeps the numbered label.
		BotLabel = if persona then persona.display else ("Dummy " .. ownerCounter),
		BotUser = if persona then persona.user else nil,
		-- The account this bot's name came from, when it came from a real one: the only id an avatar
		-- thumbnail can be drawn from (OwnerUserId is negative and renders nothing).
		BotUserId = persona and persona.realUserId,
		-- home is dummy-only; flag it pre-parent so the client nameplate can special-case it.
		IsTrainingDummy = if home ~= nil then true else nil,
		-- Anchor for broadcast position quantization (spawn point); set pre-parent so it replicates
		-- with the kart. Server encodes offsets from inst.poseOrigin, spectator decodes with this.
		PoseOrigin = cf.Position,
	}, persona and persona.modelName)
	if not inst then
		BotPersona.release(persona)
		return nil
	end
	-- LATE-BOUND AVATAR. At scale the identity pool outruns its web refill, and a persona rolled
	-- while it was dry carries a generated name and no BotUserId -- so every photo surface (action
	-- feed, mini leaderboard, scoreboard) correctly blanks its tile. The name is on screen and must
	-- not change mid-race; the PHOTO can land late. Adopt the next fetched identity, stamp the kart,
	-- and the surfaces pick it up on their next repaint. persona.identity is set so release()
	-- returns the account to the pool with the bot.
	if persona and not persona.realUserId then
		local model = inst.kartModel
		task.spawn(function()
			for _ = 1, 20 do
				task.wait(3)
				if not model.Parent then
					return
				end
				local identity = BotIdentity.take()
				if identity then
					persona.identity = identity
					persona.realUserId = identity.userId
					model:SetAttribute("BotUserId", identity.userId)
					return
				end
			end
		end)
	end
	inst.poseOrigin = cf.Position
	if locked then
		inst.kartModel:SetAttribute("Parked", true) -- peers' contact resolver ignores it while held
	end
	-- The bot's ability skins. `Skin_<abilityId>` is the ONE hook the whole skin chain reads (Karts
	-- getSkin), so this single write gives the bot that skin's held prop, projectile art, victim
	-- screen overlay and action-feed verb. Set as attributes rather than in the spawn table because
	-- the names are per-ability.
	for abilityId, skinId in (persona and persona.abilitySkins or {}) do
		inst.kartModel:SetAttribute("Skin_" .. abilityId, skinId)
	end
	local sense = RaycastParams.new()
	sense.FilterType = Enum.RaycastFilterType.Exclude
	sense.IgnoreWater = true
	sense.FilterDescendantsInstances = { inst.kartModel }
	local _, yaw = cf:ToOrientation()
	local layerPath = nodePathByLayer[layer]
	-- This bot's own place in the cast order, rolled once and carried for the whole race. Everything
	-- that waits adds it, so the bot reads as an early user or a late one rather than as noise.
	local castOffset = rollRange(BotConfig.CastStagger)
	-- The rack, resolved once: each entry carries whether it needs a victim and when it may next fire.
	-- Staggered by slot on top of the bot's own offset, so its three do not all come up together and
	-- turn into three casts in six seconds followed by a quiet minute.
	local rackReady = os.clock() + BotConfig.CastGrace + castOffset
	local rack: { { id: string, targeted: boolean, range: number, readyAt: number } } = {}
	local banned = bansByLayer[layer] or {}
	for _, id in (persona and persona.abilities or {}) do
		local entryCfg = if table.find(banned, id) then nil else AbilityConfigs.get(id)
		if entryCfg then
			table.insert(rack, {
				id = id,
				targeted = entryCfg.CanActivate ~= nil,
				-- The ability's OWN reach, never further than a bot ever engages from. A bot names its
				-- victim and force-casts, which skips CanActivate -- so without this a 40-stud magnet
				-- drags a kart from the far side of the map.
				range = math.min(entryCfg.Range or BotConfig.TargetRange, BotConfig.TargetRange),
				readyAt = rackReady + #rack * BotConfig.RackStagger,
			})
		end
	end
	local bot: Bot = {
		inst = inst,
		layer = layer,
		ownerId = ownerId,
		kartId = kartId,
		catchupBonus = 0,
		catchupAccel = 0,
		driftMatch = driftMatchFor(inst.stats),
		teamId = teamId or "FFA",
		abilities = rack,
		abilityId = rack[1] and rack[1].id,
		targeted = rack[1] ~= nil and rack[1].targeted,
		persona = persona,
		mind = if persona
			then BotPilot.newMind(
				persona.tier,
				yaw,
				sense,
				if layerPath then RoadPath.nearestIndex(layerPath, cf.Position) else 0,
				profile.bendEvery,
				laneFor(racerIndex),
				BotPilot.aggressionFor(persona.tier, profile),
				inst.kartModel
			)
			else nil,
		tick = 0,
		seq = 0,
		nextCast = os.clock() + BotConfig.CastGrace + castOffset,
		castOffset = castOffset,
		stuck = 0,
		posesSent = 0,
		progressIdx = 0,
		progressTick = 0,
		offRoad = 0,
		wedges = 0,
		locked = locked,
		poseEntry = {
			slot = inst.poseSlot,
			px = 0, py = 0, pz = 0,
			vx = 0, vy = 0, vz = 0,
			yaw = 0,
			collided = false,
			driftTier = 0,
			drift = false,
			onGround = true,
			boost = false,
			recvT = 0,
		},
		gapJitter = (math.random() * 2 - 1) * profile.jitter,
		governed = false,
		paceAlly = false,
		peers = {},
		contactHits = {},
		contactInfo = {},
		nearby = {},
		nearbyPool = {},
		restTicks = 0,
		slept = false,
		effectCount = 0,
		effectAttrs = {},
		blindSteer = 0,
		blindReadAt = 0,
		spawnCF = cf,
		home = home,
	}
	local mind = bot.mind
	if mind and persona and not home then
		mind.strikeAggression = BotPilot.strikeAggressionFor(persona.tier, profile)
		mind.strikeBudget = profile.strikeBudget or BotConfig.Racecraft.StrikeBudget
		mind.strikeRam = profile.strikeRam ~= false
		mind.ledger = strikeLedgerFor(layer)
	end
	-- HALF-RATE SIM for racing bots (Kart_BotHalfRate ~= false). The pose stream clients draw bots
	-- from is 30Hz, so a 60Hz server sim spends half its raycasts/pilot/contact on poses that never
	-- leave the machine. FixedDt is doubled to match -- stats is per-instance (resolveForModel builds
	-- a fresh table) and every time-based term in the sim scales off it, so real-time behaviour
	-- holds. Dummies stay at full rate: they sleep on their own, and a shove should settle crisply.
	local liteHalfRate = not home and workspace:GetAttribute("Kart_BotHalfRate") ~= false
	local liteGround = not home and workspace:GetAttribute("Kart_BotLiteGround") ~= false
	if liteHalfRate or liteGround then
		-- resolveForModel FREEZES its result; a bot takes a private mutable copy before overriding.
		-- Every reader reaches stats through inst, so swapping the field re-points them all.
		inst.stats = table.clone(inst.stats)
	end
	if liteHalfRate then
		bot.simEvery = 2
		inst.stats.FixedDt = (inst.stats.FixedDt or 1 / 60) * 2
	end
	-- Profiled hottest server line: sampleSuspension's obstacle grid is 5 of its 9 casts and runs on
	-- every flat-ground step. A bot doesn't need crate ride-up -- a tall prop reads as a wall through
	-- the sweep, a low curb still climbs through the wheel rays -- so racing bots cast 4, not 9.
	if liteGround then
		inst.stats.SimRideUpObstacles = false
		inst.stats.SimLiteWalls = true
	end
	bot.getContact = function(probe: BasePart)
		return bot.contactInfo[probe]
	end
	-- Effects are stamped as `Effect_<Kind>_<field>` attributes. Track how many are live so the sim
	-- can skip the whole pump while there are none; the count falls back to 0 as Effects.clear
	-- removes them, which is what re-arms the skip.
	bot.catchupBonus = readNumberAttr(inst.kartModel, "CatchupBonus")
	bot.catchupAccel = readNumberAttr(inst.kartModel, "CatchupAccel")
	bot.effectConn = inst.kartModel.AttributeChanged:Connect(function(name: string)
		-- CACHED, not polled. stepBot read both of these off the model EVERY frame for every bot, and
		-- Catchup writes them quantized (steps of 1 and 0.05) so they almost never move -- measured at
		-- 5.8% of TOTAL server time in Instance.GetAttribute alone, on a 5-bot grid.
		if name == "CatchupBonus" then
			bot.catchupBonus = readNumberAttr(inst.kartModel, name)
			return
		elseif name == "CatchupAccel" then
			bot.catchupAccel = readNumberAttr(inst.kartModel, name)
			return
		end
		if string.sub(name, 1, 7) ~= "Effect_" then
			return
		end
		if name == "Effect_Slip_Until" then
			local v = inst.kartModel:GetAttribute(name)
			bot.slipUntil = if typeof(v) == "number" then v else nil
		end
		local live = inst.kartModel:GetAttribute(name) ~= nil
		if live == (bot.effectAttrs[name] == true) then
			return
		end
		bot.effectAttrs[name] = live or nil
		bot.effectCount += if live then 1 else -1
		if bot.effectCount < 0 then
			bot.effectCount = 0
		end
	end)
	table.insert(bots, bot)
	stampBotAbility(bot)
	-- A driver in the seat. An empty kart is what reads as "bot" from fifty studs away, before any
	-- name or line does; a dummy gets its rider from TrainingDummyService instead. When the persona
	-- wears a real account, that account's own avatar is the body — same route the Wingman skin takes.
	--
	-- DEFERRED, and staggered. spawnOnPads builds the whole grid in one synchronous loop (it has to —
	-- Match reads roster() on the next line to register teams), and seating a rider is the expensive
	-- half: a 17-part avatar with ~50 constraints, a DriverMount weld and a LoadAnimation, per bot.
	-- Doing that inline is what put a ~56 ms stall on the frame a grid spawned. The kart is there
	-- immediately; the driver arrives a few frames later, during Selection, when nobody is looking.
	if persona then
		local seatIndex = #bots
		task.delay(seatIndex * RIDER_STAGGER, function()
			if inst.kartModel.Parent then
				DummyRider.seat(inst.kartModel, kartId, persona.rigName, persona.look, persona.avatarRig, persona.realUserId)
				if avatarLogOn then
					local pooled, described, built = BotIdentity.avatarStats()
					local route = if persona.avatarRig then "REAL (built)"
						elseif DummyRider.isPublished(persona.realUserId) then "REAL (cached)"
						else "fallback rig " .. tostring(persona.rigName)
					Log.printf("[BotAvatar] %s (%s): %s | pool %d, %d described, %d built",
						tostring(persona.user), tostring(persona.realUserId), route, pooled, described, built)
				end
			end
		end)
	end
	return bot
end

-- Half the map's node spacing, cached per layer: the reach of the "am I still on the road" test
-- below. Walking the whole chain to find it is a per-map constant, not a per-tick one.
local roadReachByLayer: { [string]: number } = {}

local function roadReach(layer: string, path: RoadPath.Path): number
	local reach = roadReachByLayer[layer]
	if not reach then
		reach = RoadPath.meanSpacing(path) * 0.5 + OFF_ROAD_SLACK
		roadReachByLayer[layer] = reach
	end
	return reach
end

-- Is this bot still on the track? Measured against the node it is TRACKING (RoadPath.track creeps it
-- along the chain, so it is the node the bot is driving past, not whichever one happens to be
-- closest). Anything further out sideways than half a span plus a road's width, or further under the
-- node than a steep span can account for, is scenery.
local function onRoad(b: Bot, pos: Vector3): boolean
	local mind = b.mind
	local path = nodePathByLayer[b.layer]
	if not (mind and path) then
		return true -- no chain to be off: the fall plane is the only guard this layer has
	end
	local node = path.positions[mind.nodeIdx]
	if not node then
		return true
	end
	if pos.Y < node.Y - OFF_ROAD_DROP then
		return false
	end
	local dx, dz = pos.X - node.X, pos.Z - node.Z
	local reach = roadReach(b.layer, path)
	return (dx * dx + dz * dz) <= reach * reach
end

-- The Y below which this bot counts as fallen: mostly relative to the road node it is on (see
-- FALL_BELOW_NODE), never below the plane the players on this layer are rescued at.
local function fallYFor(b: Bot): number
	local y = fallYByLayer[b.layer] or -math.huge
	local mind = b.mind
	local path = nodePathByLayer[b.layer]
	if mind and path then
		local node = path.positions[mind.nodeIdx]
		if node then
			y = math.max(y, node.Y - FALL_BELOW_NODE)
		end
	end
	local mapY = mapFallYByLayer[b.layer]
	if mapY then
		y = math.max(y, mapY)
	end
	return y
end

-- Put a fallen bot back on the track, the same shape as the player recovery (KartService's
-- respawnNearestTrack): the road node nearest where it was LAST GROUNDED, facing down-track. Anchored
-- to the grounded sample rather than to where it ended up, or a ramp-fling forward would pay the bot
-- the track it skipped. A map with no road path has no known-good pose but the start pad.
local function placeBot(b: Bot, cf: CFrame)
	local state = b.inst.state
	local _, yaw = cf:ToOrientation()
	state.position = cf.Position + Vector3.new(0, (b.inst.stats and b.inst.stats.RestingYOffset or 2) + 2, 0)
	state.yaw = yaw
	state.velDirAngle = yaw
	state.velocity = 0
	state.verticalVel = 0
	state.airHorizontalVel = nil
	b.stuck = 0
end

local function recoverToTrack(b: Bot, toPad: boolean?, advance: number?)
	local anchor = if toPad then b.spawnCF else (b.lastRoadCF or b.spawnCF)
	local path = nodePathByLayer[b.layer]
	local target: CFrame? = nil
	if anchor and not toPad and path and #path.positions >= 2 then
		-- The index the anchor pose was TRACKING wins over a proximity search: nearest is XZ-only, and
		-- Underwater's legs run back over each other. Proximity is the fallback for a bot that has not
		-- had a grounded sample yet (recovered before it ever drove).
		local idx = b.lastRoadIdx or RoadPath.nearestIndex(path, anchor.Position)
		-- PAST the stall, not back to it: a corner the pilot cannot drive is one it will fail again from
		-- the same node, so a recovery that restores the index is a loop the bot never leaves.
		if advance and advance > 0 then
			local n = #path.positions
			idx = if path.loop then (idx + advance - 1) % n + 1 else math.min(idx + advance, n)
		end
		local node = path.positions[idx]
		local heading = RoadPath.headingAt(path, node)
		local _, anchorYaw = anchor:ToOrientation()
		local yaw = if heading then math.atan2(heading.Z, -heading.X) else anchorYaw
		target = CFrame.new(node) * CFrame.fromOrientation(0, yaw, 0)
		if b.mind then
			b.mind.nodeIdx = idx
		end
		b.lastRoadIdx = idx
	end
	target = target or anchor
	if not target then
		return
	end
	placeBot(b, target :: CFrame)
end

-- GHOST TIER. A match layer with ZERO pose recipients -- no human racing in it, nobody spectating
-- it -- is a race nobody can perceive, and the full sim (4 wheel raycasts + wall probes + pilot +
-- contact per bot per 1/60th) is fidelity spent on the void. Such a bot advances kinematically
-- along its layer's waypoints instead: lap progress, standings and the Matches board stay honest,
-- and the moment anyone spectates (PoseRelevance buckets them next Heartbeat) the layer drops out
-- of the ghost set and Tick.run resumes from a state that is already on the racing line. This is
-- what lets one server hold dozens of bot matches: only the watched ones cost anything.
-- Gate: workspace Kart_GhostSim ~= false.
local GHOST_WP_REACH = 12
local GHOST_PACE_BASE = 0.62 -- fraction of BaseTopSpeed the slowest ghost cruises at
local GHOST_PACE_STEP = 0.02 -- per-bot spread so a ghost field strings out instead of stacking

-- The gate is a hand-set switch; reading it per Heartbeat is 60 lookups a second to learn a
-- boolean that changes when a developer flips it.
local GHOST_ATTR = "Kart_GhostSim"
local ghostSimOff = workspace:GetAttribute(GHOST_ATTR) == false
workspace:GetAttributeChangedSignal(GHOST_ATTR):Connect(function()
	ghostSimOff = workspace:GetAttribute(GHOST_ATTR) == false
end)

-- Resolved once per Heartbeat by the step below; isGhost reads it as an upvalue so the closure is
-- built once at load instead of once per frame.
local ghosts: { [string]: boolean }? = nil

local function ghostLayerSet(): { [string]: boolean }?
	if ghostSimOff then
		return nil
	end
	local set: { [string]: boolean } = {}
	for _, b in bots do
		local layer = b.layer
		if set[layer] == nil then
			-- hasOwnWorld, not isMatch: training has its own recipient list, so its bots can ghost when
			-- nobody is in there. Only the lobby's shared "" is always perceivable.
			if b.home or not MatchLayer.hasOwnWorld(layer) then
				set[layer] = false
			else
				local rec = PoseRelevance.recipients(layer)
				set[layer] = rec ~= nil and #rec == 0
			end
		end
	end
	return set
end

local function isGhost(b: Bot): boolean
	return ghosts ~= nil and ghosts[b.layer] == true
end

local function ghostStep(b: Bot, dt: number)
	if b.locked then
		return -- held on the start line; release() lets the field go at GO
	end
	local wps = waypointsByLayer[b.layer]
	if not wps or #wps < 2 then
		return
	end
	local state = b.inst.state
	local i = b.ghostWp or 1
	local target = wps[i]
	local pos = state.position
	local flat = Vector3.new(target.X - pos.X, 0, target.Z - pos.Z)
	if flat.Magnitude < GHOST_WP_REACH then
		i = (i % #wps) + 1
		b.ghostWp = i
		target = wps[i]
		flat = Vector3.new(target.X - pos.X, 0, target.Z - pos.Z)
	end
	local speed = (b.inst.stats.BaseTopSpeed or 80) * (GHOST_PACE_BASE + (b.ownerId % 7) * GHOST_PACE_STEP)
	local dist = flat.Magnitude
	local dir = if dist > 1e-3 then flat.Unit else Vector3.zero
	local newPos = pos + dir * math.min(speed * dt, dist)
	-- Eased toward the node line's height so hills still read; nothing here can fall or tunnel.
	local y = pos.Y + ((target.Y + 2) - pos.Y) * math.min(1, dt * 4)
	state.position = Vector3.new(newPos.X, y, newPos.Z)
	if dist > 1e-3 then
		state.yaw = math.atan2(dir.Z, -dir.X) -- kart forward is local -X
	end
	state.velocity = speed
	state.onGround = true
	b.tick += 1
end

-- One fixed sim step for one bot: real Tick.run only — pose write + streaming happen once per
-- Heartbeat in writeBot. A locked bot runs the sim with braked input so it ground-snaps and SITS on
-- its pad like a held player (revving, so GO pays it a launch). A racing bot drives BotPilot's input;
-- if it noses into a wall and stalls it briefly REVERSES to peel off — never a teleport.
-- A pilot steers off the road path, not the screen, so without this the Slip weave is corrected before it shows.
local function driveSlimed(b: Bot, input: any, state: any)
	local now = workspace:GetServerTimeNow()
	if now >= (b.slipUntil :: number) then
		b.slipUntil = nil
		return
	end
	local slimed = BotConfig.Slimed
	if now >= b.blindReadAt then
		b.blindReadAt = now + slimed.ReactionSeconds
		b.blindSteer = input.steer
	end
	input.steer = b.blindSteer
	local top = b.inst.stats.BaseTopSpeed
	if typeof(top) == "number" and state.velocity > top * slimed.SpeedShare then
		input.throttle = false
		input.slow = true
	end
end

local function stepBot(b: Bot)
	local inst = b.inst
	if not (inst.kartModel.Parent and inst.rootPart.Parent) then
		return
	end
	local state = inst.state

	-- Genuine fall off the map (usually an ability fling). Rare: the pilot keeps bots on the track, so
	-- this is a safety net, not per-tick recovery.
	local fallY = fallYFor(b)
	if b.spawnCF and state.position.Y < fallY then
		-- Once per bot, and verbose-only: the plane is mostly road-relative, so a dip or a landing that
		-- ducks under the node line trips it on perfectly ordinary track. It is still worth a line when
		-- someone is looking, because a plane set ABOVE the road is invisible from the outside — the bot
		-- simply keeps reappearing.
		if not b.fellOnce then
			b.fellOnce = true
			Log.printf("[BotDriver] %s fell below the layer plane (y=%.0f < %.0f) — put back on the track",
				tostring(b.persona and b.persona.user or b.ownerId), state.position.Y, fallY)
		end
		-- A held bot goes back to its own pad, not to the nearest road node: the grid order is the
		-- hold. Recovering it at all matters because nothing else ever will — it would fall forever.
		recoverToTrack(b, b.locked)
		b.offRoad = 0
	elseif not b.locked and b.home == nil and not onRoad(b, state.position)
		and not KartHealthConfig.recentlyKnocked(inst.kartModel, workspace:GetServerTimeNow()) then
		-- Off the road but not below anything: the water on Underwater, a ledge, the scenery behind a
		-- barrier. Given OFF_ROAD_TICKS to drive itself back on before the recovery does it, because a
		-- bot that clips a verge and rejoins should never be teleported for it.
		b.offRoad += 1
		if b.offRoad >= OFF_ROAD_TICKS then
			b.offRoad = 0
			Log.printf("[BotDriver] %s left the road (y=%.0f) -- put back on the track",
				tostring(b.persona and b.persona.user or b.ownerId), state.position.Y)
			recoverToTrack(b)
		end
	else
		b.offRoad = 0
	end

	b.tick += 1

	-- Unwedge without teleporting: after ~STUCK_TICKS of crawling (nose in a wall), reverse for a
	-- short burst while still steering, which peels the kart off; then try forward again.
	local reversing = false
	if not b.locked and math.abs(state.velocity) < 3 then
		b.stuck += 1
		-- Only a RACER counts a wedge. A parked dummy is stopped by definition, and a bot being held
		-- still by an ability is not stuck on anything -- both would otherwise bank three "wedges" and
		-- be set back on the road for standing where they were told to.
		if b.stuck == STUCK_TICKS and b.mind and not b.home and b.effectCount == 0
			and not KartHealthConfig.recentlyKnocked(inst.kartModel, workspace:GetServerTimeNow()) then
			local now = os.clock()
			b.wedges = if b.wedgeAt and now - b.wedgeAt < WEDGE_MEMORY then b.wedges + 1 else 0
			b.wedgeAt = now
		end
		if b.stuck >= STUCK_TICKS then
			reversing = true
			if b.mind then
				BotPilot.shy(b.mind, if b.wedges % 2 == 0 then 1 else -1)
			end
			if b.stuck >= STUCK_TICKS + 24 then
				b.stuck = 0
			end
		end
	else
		b.stuck = 0
	end

	-- Backing off it and steering away has not worked three times running, so it is not something the
	-- pilot can drive around: it is a post it re-aims at, or a slot between two props. Put it back on
	-- the road -- a bot parked against scenery for a whole race is worse than a set-back nobody saw.
	if b.wedges >= WEDGE_GIVE_UP then
		b.wedges = 0
		b.wedgeAt = nil
		b.stuck = 0
		reversing = false
		Log.printf("[BotDriver] %s wedged on the same thing %d times -- put back on the track",
			tostring(b.persona and b.persona.user or b.ownerId), WEDGE_GIVE_UP)
		recoverToTrack(b)
	end

	-- A settled training dummy is doing nothing that needs simulating. Woken by any shove
	-- (pushDummy/aimDummy raise velocity) or any stamped effect, and stepped occasionally anyway so
	-- ground-snap stays honest.
	if b.home and b.effectCount == 0 and math.abs(state.velocity) < 0.05 and state.onGround then
		b.restTicks += 1
		if b.restTicks > REST_AFTER_TICKS and (b.restTicks % REST_KEEPALIVE) ~= 0 then
			b.slept = true -- nothing moved: writeBot has nothing to publish either
			return
		end
	else
		b.restTicks = 0
	end
	b.slept = false

	local mind = b.mind
	local input
	if not mind then
		-- A dummy: neutral, braked input so it ground-snaps and holds its pose. One shared table --
		-- every dummy's input is identical but for the tick number, Tick.run only reads it, and the
		-- alternative was a table per dummy per tick.
		DUMMY_INPUT.tick = b.tick
		input = DUMMY_INPUT
	elseif reversing then
		input = BotPilot.unwedge(mind, b.tick, if b.wedges % 2 == 0 then 1 else -1)
	else
		input = BotPilot.step(mind, state, inst.stats, nodePathByLayer[b.layer], b.tick, b.locked, b.peers,
			BotHazards.forLayer(b.layer, nodePathByLayer[b.layer]))
		if b.slipUntil and not b.locked then
			driveSlimed(b, input, state)
		end
	end

	-- Kart-vs-kart contact, from the BOT's side. BotConfig.BotContact = "off" leaves the world without
	-- a getKartContact, which is how bots shipped originally: nothing pushes them, and a player still
	-- feels every hit because their own client resolves it (RemoteContactProvider). Rebuilt per step
	-- off live authoritative state, because the server never moves a Body for a physical query to find.
	if BotConfig.BotContact == "off" then
		inst.world.preTickContacts = nil
		inst.world.getKartContact = nil
	else
		local now = workspace:GetServerTimeNow()
		BotContact.capture(inst, b.peers, b.contactHits, b.contactInfo, now,
			BotContact.ghosting(inst.kartModel, now), BotConfig.BotContact)
		if #b.contactHits > 0 then
			inst.world.preTickContacts = b.contactHits
			inst.world.getKartContact = b.getContact
		else
			-- Nothing near: clear both, or KartContact falls back to a physical overlap query against
			-- probes the server never moved.
			inst.world.preTickContacts = nil
			inst.world.getKartContact = nil
		end
	end

	-- The slipstream reads every kart in reach, not only the ones touching (Kart/Sim/Step/Slipstream).
	if mind then
		BotContact.nearby(inst, b.peers, b.nearby, b.nearbyPool, inst.stats.DraftRange or 0, workspace:GetServerTimeNow())
		inst.world.nearbyKarts = b.nearby
		inst.world.draftScale = BotConfig.Rivalry.DraftScale
	end

	-- Mirror the driver client's pre-tick setup, then run the authoritative sim.
	Wallcast.setCurrentKart(inst.rootPart, inst.overlapProbe)
	local prevY = state.position.Y
	Tick.run(state, input, inst.world, inst.stats)
	-- Same measurement OwnKartView takes: the grounded world velocity is flat without it, so a bot on
	-- a slope would stream a vector spectators predict a flat path from (see MathUtil.worldVelocity).
	b.vertRate = (state.position.Y - prevY) / (inst.stats.FixedDt or (1 / 60))
	-- Pump server-stamped ability effects (slow/knockback/brakesCut/stun/fling/…) into the bot's state,
	-- post-tick like OwnKartView does for a player, so bots actually react to abilities used on them.
	-- Gated: with nothing stamped there is nothing for nineteen kinds to do, and asking them anyway is
	-- ~50 attribute reads per bot per tick.
	if b.effectCount > 0 then
		Effects.apply(state, inst.kartModel, inst.stats)
	end

	-- A parked dummy only ever moves because something is moving it: an ability (its whole reason to
	-- exist -- left alone here, that motion is the effect's) or a ram. Anything else it must bleed off
	-- on the line it started along, because Tick eases velDirAngle onto the kart's yaw every step and
	-- a locked dummy never steers: whatever nudges it, the motion turns into travel straight down its
	-- own nose, and with no brake in DUMMY_INPUT it drives off across the training area by itself.
	if b.home then
		if b.effectCount > 0 then
			b.pushAngle = nil
		elseif math.abs(state.velocity) <= DUMMY_STOP_SPEED then
			state.velocity = 0
			b.pushAngle = nil
		else
			if b.pushAngle == nil then
				-- Motion with no ram behind it (pushDummy stamps the line) and no effect stamped. Bled
				-- off like a shove either way; logged once per dummy because the CAUSE is still open --
				-- it is the "the dummies came alive" report, and this is where it would show itself.
				b.pushAngle = state.velDirAngle
				Log.printf("[BotDriver] dummy %d started moving unbidden (v=%.1f) -- damped",
					b.ownerId, state.velocity)
			end
			state.velDirAngle = b.pushAngle
			state.velocity *= math.exp(-(inst.stats.FixedDt or (1 / 60)) / DUMMY_SHOVE_TAU)
		end
	end

	-- Grounded sample for the fall recovery. Every quarter second: it only has to be a place the bot
	-- was legitimately driving, and a CFrame per bot per tick is allocation for nothing.
	-- ON THE ROAD is the condition, not merely grounded: the seabed under a water map is grounded too,
	-- and sampling it anchors the recovery to the place the bot has to be rescued FROM.
	if b.mind and state.onGround and (b.tick % ROAD_SAMPLE_TICKS) == 0 and onRoad(b, state.position) then
		b.lastRoadCF = CFrame.new(state.position) * CFrame.fromOrientation(0, state.yaw, 0)
		b.lastRoadIdx = b.mind.nodeIdx
	end

	local mind = b.mind
	-- Steer trace: what the weave is actually made of, at 10Hz for ONE bot. err is the pursuit's own
	-- heading error, avoid/line the two lateral terms stacked on top of it.
	if mind and not b.locked and steerLogFor == b.ownerId and (b.tick % 6) == 0 then
		-- `poses` is the other half of the answer: pair it with the client's [KartLOD] since_pose. Poses
		-- leaving here while the viewer sees none means the kart froze on the wire, not in the sim.
		Log.printf("[BotSteer] pos=%.0f,%.0f,%.0f v=%3.0f err=%+.3f steer=%+.2f avoid=%+.1f node=%d target=%.0f poses=%d slot=%s",
			state.position.X, state.position.Y, state.position.Z, state.velocity, mind.err, mind.steer,
			mind.avoid, mind.nodeIdx, mind.speedTarget or -1, b.posesSent, tostring(b.inst.poseSlot))
		b.posesSent = 0
	end
	if mind and not b.locked and b.home == nil and (b.tick % ROAD_SAMPLE_TICKS) == 0
		and (b.effectCount > 0 or KartHealthConfig.recentlyKnocked(inst.kartModel, workspace:GetServerTimeNow())) then
		-- The clock restarts, or the rescue fires the moment a long daze or knock ends.
		b.progressTick = b.tick
	elseif mind and not b.locked and b.home == nil and (b.tick % ROAD_SAMPLE_TICKS) == 0 then
		local path = nodePathByLayer[b.layer]
		local delta = mind.nodeIdx - b.progressIdx
		if path and path.loop then
			delta = RoadPath.loopDelta(mind.nodeIdx, b.progressIdx, #path.positions)
		end
		if delta > 0 or b.progressTick == 0 then
			b.progressIdx = mind.nodeIdx
			b.progressTick = b.tick
		elseif b.tick - b.progressTick >= NO_PROGRESS_TICKS then
			local node = path and path.positions[mind.nodeIdx]
			Log.printf("[BotDriver] %s made no progress past node %d for %ds -- put back on the track",
				tostring(b.persona and b.persona.user or b.ownerId), b.progressIdx, NO_PROGRESS_TICKS // 60)
			-- The node alone never says WHY: stopped or circling, driven or not, blocked or not, on its
			-- line or not, and what the pilot thinks the corner is.
			Log.printf("[BotDriver]   pos=%.0f,%.0f,%.0f v=%.1f yaw=%.2f velDir=%.2f ground=%s wall=%s hit=%s surf=%s",
				state.position.X, state.position.Y, state.position.Z, state.velocity, state.yaw,
				state.velDirAngle or 0, tostring(state.onGround), tostring(state.wallHitFlag),
				tostring(state.collidedThisTick), tostring(state.surfaceName))
			Log.printf("[BotDriver]   input thr=%s brk=%s steer=%.2f | node %d is %.0f studs off | target=%.0f radius=%.0f effects=%d",
				tostring(input and input.throttle), tostring(input and input.brake),
				if input then input.steer else 0, mind.nodeIdx,
				if node then (node - state.position).Magnitude else -1,
				mind.speedTarget or -1, mind.radius, b.effectCount)
			recoverToTrack(b, false, NO_PROGRESS_ADVANCE)
			b.progressTick = b.tick
		end
	end
end

-- Per-Heartbeat pose write + stream, after all of this frame's substeps.
--
-- `simNow` is THE INSTANT THIS POSE DESCRIBES on the server clock, and it is not "now": the fixed-step
-- loop leaves `accumulator` seconds of real time unsimulated, so the state written here is up to one
-- sim step (16.7 ms) old. Stamping it "now" was a lie of up to 4 studs at racing pace, sawtoothing
-- with the beat between the server's frame time and the 60 Hz sim -- and the viewer builds EVERYTHING
-- off that stamp: interpolation segment length, derived yaw rate, and the measured prediction error
-- that decides how far a kart may be predicted. So a wrong stamp does not merely jitter the kart, it
-- also convinces the viewer its own prediction is bad and makes it fall further behind. Stamped
-- honestly, consecutive bot poses land exactly one sim step apart -- a perfectly uniform timeline,
-- which is the smoothest thing a stream can hand an interpolator.
local function writeBot(b: Bot, simNow: number)
	if b.slept then
		return -- rested dummy: its pose, its attributes and its stream are all exactly what they were
	end
	local inst = b.inst
	if not (inst.kartModel.Parent and inst.rootPart.Parent) then
		return
	end
	local state = inst.state

	-- Physical Body NOT written per-tick (see Inbound): it auto-replicated to every client for nothing.
	-- Server readers use inst.state via KartRegistry / the Karts.getPos provider. DEFAULT-OFF rollback
	-- gate: set workspace Kart_ServerWriteBody=true to restore the old anchored write.
	local model = inst.kartModel
	-- The rubber-band assist LapTracker writes per racer. A player's own client mirrors these into its
	-- sim (OwnKartView); a bot has no client, so this is where they land.
	--
	-- ...but NOT while BotGovernor is pacing this bot. Catchup only ever pushes a straggler forward,
	-- and the governor is already deciding how hard this bot should be trying in both directions —
	-- two bands pulling opposite ways surge, which is the exact failure Catchup's header warns about.
	-- A governed bot gets the SAME assist derived from its own form instead: form above 1 raises what
	-- the pilot asks for, and a bot already flat out has nothing left to ask, so without this a player
	-- who pulls half a lap clear is chased by karts that cannot physically close.
	-- The CONCEDED profile while this layer is conceding, same as pace(): the chase is derived from
	-- maxForm, and a bot still carrying form from before the band was raised would otherwise be handed
	-- a straggler's assist on the one lap it is meant to be giving away.
	local layerProfile = concededByLayer[b.layer or ""] or pressedByLayer[b.layer or ""]
		or profileByLayer[b.layer or ""] or BotConfig.profileFor(nil)
	-- The no-drift payment rides UNDER both branches: it is not an assist and it is not a band, it is
	-- the speed the driver of this kart would have had. A conceding bot keeps it too -- the concession
	-- is supposed to be a driver easing off, not one that suddenly cannot reach the field's pace.
	if b.governed then
		local chase = math.clamp(((b.mind and b.mind.form or 1) - 1) / math.max(layerProfile.maxForm - 1, 1e-3), 0, 1)
		state.catchupBonus = b.driftMatch + (layerProfile.chaseBonus or 0) * chase
		state.catchupAccel = (layerProfile.chaseAccel or 0) * chase
	else
		state.catchupBonus = b.driftMatch + (b.catchupBonus or 0)
		state.catchupAccel = b.catchupAccel or 0
	end
	if gates.writeBody then
		inst.rootPart.CFrame = CFrame.new(state.position) * CFrame.fromOrientation(0, state.yaw, 0)
	end
	-- Effect-sync attributes, written only when they actually change (see Bot.attr*). DEBUG GATE:
	-- Kart_ReplicateAttrs=false skips them (measure attr share).
	if gates.replicateAttrs then
		local drift, ground, boost = state.drift == true, state.onGround == true, state.boostTimer > 0
		if drift ~= b.attrDrift then
			b.attrDrift = drift
			model:SetAttribute("Drifting", drift)
		end
		if ground ~= b.attrGround then
			b.attrGround = ground
			model:SetAttribute("OnGround", ground)
		end
		if boost ~= b.attrBoost then
			b.attrBoost = boost
			model:SetAttribute("BoostActive", boost)
		end
		-- DriftTier rides the pose broadcast below (see Inbound), not a global reliable attribute.
	end
	-- Speed no longer replicated (see Inbound) -- it was the recv hog. DEFAULT-OFF rollback gate.
	if gates.replicateSpeed then
		model:SetAttribute("Speed", math.round(state.velocity)) -- rounded: no-op if unchanged
	end

	-- Stream pose so every client's RemoteKartView interpolates it (same Blink KartPose the human
	-- driver's client produces via KartService/Net/Inbound). A racing bot enqueues EVERY stepped frame
	-- and lets the flush set the rate (see the header). Parked DUMMIES enqueue only while they move and
	-- go silent once settled — no bandwidth while they sit. b.layer is the bot's MatchId (passed to
	-- SpawnBotKart), so no attribute read on the hot path.
	local shouldSend = true
	if b.home ~= nil then
		shouldSend = b.lastBcastPos == nil
			or (state.position - b.lastBcastPos).Magnitude > 0.03
			or math.abs(state.yaw - (b.lastBcastYaw or state.yaw)) > 0.004
		if shouldSend then
			b.lastBcastPos = state.position
			b.lastBcastYaw = state.yaw
		end
	end
	-- SUB-GATE to pinpoint the pose hog: Kart_PoseDummies = parked training dummies (enqueue every
	-- moved frame; the PoseBatcher flush caps the wire rate) vs Kart_PoseBots = match bots.
	if shouldSend
		and gates.poseBroadcast
		and (if b.home ~= nil then gates.poseDummies else gates.poseBots) then
		local px, py, pz = MathUtil.encodePoseOffset(state.position, inst.poseOrigin)
		-- Bots are rewound like drivers, so a cast aimed at one resolves the same way — and the rewind
		-- history wants the same honest instant the wire stamp does.
		KartRegistry.recordPose(inst, simNow, state.position, state.yaw)
		-- Enqueue; PoseBatcher flushes one packed batch per layer at the rebroadcast rate, keeping only
		-- the newest entry per slot — which is what caps this every-frame stream for free.
		local bvx, bvy, bvz = MathUtil.encodePoseVel(MathUtil.worldVelocity(
			state.onGround, state.velocity, state.velDirAngle, state.verticalVel, state.airHorizontalVel,
			b.vertRate))
		local e = b.poseEntry
		-- Collision is an EVENT, and this pose may overwrite one that never got flushed — so carry the
		-- flag forward until the entry holding it has actually gone out. Everything else here is state,
		-- where latest-wins is exactly right.
		local layerId = b.layer or ""
		local collided = state.collidedThisTick == true
			or (e.collided == true and PoseBatcher.isPending(layerId, inst.poseSlot))
		e.slot = inst.poseSlot
		e.px, e.py, e.pz = px, py, pz
		e.vx, e.vy, e.vz = bvx, bvy, bvz
		e.yaw = state.yaw
		e.collided = collided
		e.driftTier = state.driftTier
		-- Same three cosmetic bools the human path packs (PoseBatcher Flags), so a bot's flames and
		-- flips survive Kart_ReplicateAttrs being off exactly like a player's.
		e.drift = state.drift == true
		e.onGround = state.onGround == true
		e.boost = (state.boostTimer or 0) > 0
		e.recvT = simNow
		PoseBatcher.enqueue(layerId, e)
		b.posesSent += 1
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
		local frameStart = os.clock()
		-- Drop bots whose kart was destroyed externally (scene wiped / despawned without clearLayer)
		-- so the loop can't spin on zombies and stopIfEmpty() actually disconnects when none remain.
		-- The racer/dummy split perf reports comes off the same pass rather than its own.
		local hasDead = false
		local racing = 0
		for _, b in bots do
			if not (b.inst.kartModel.Parent and b.inst.rootPart.Parent) then
				hasDead = true
			elseif not b.home then
				racing += 1
			end
		end
		if hasDead then
			local alive: { Bot } = {}
			for _, b in bots do
				if b.inst.kartModel.Parent and b.inst.rootPart.Parent then
					table.insert(alive, b)
				else
					-- Loud: the ORDERLY way a bot goes is clearLayer/despawnDummy, which take it out of
					-- `bots` and never reach here. Getting here means something else destroyed the kart
					-- under a live bot -- and on a thin grid that is what ends the match (Match.abandoned).
					warn(string.format("[BotDriver] %s on layer %q lost its kart mid-race — culled",
						tostring((b.persona and b.persona.user) or b.ownerId), b.layer))
					BotPersona.release(b.persona)
					KartService:DestroyBotKart(b.inst) -- frees the octree node too
				end
			end
			bots = alive
			stopIfEmpty()
		end
		if #bots == 0 then
			return
		end
		-- Ghost tier resolved once per Heartbeat (see ghostLayerSet): a nil set means the gate is off
		-- and every bot runs full.
		ghosts = ghostLayerSet()
		if steerLogOn and steerLogFor == nil then
			for _, b in bots do
				if b.mind and b.home == nil then
					steerLogFor = b.ownerId
					Log.printf("[BotSteer] tracing %s (owner %d)",
						tostring(b.persona and b.persona.user or b.ownerId), b.ownerId)
					break
				end
			end
		elseif not steerLogOn and steerLogFor ~= nil then
			steerLogFor = nil
		end
		-- Each bot's neighbours: what it steers around (BotConfig.Lanes) and what may push it. Built
		-- whatever BotContact says, because the pilot reads the same list -- capture() decides per mode
		-- which of them actually push. Membership (not position) is what changes slowly, so this is per
		-- Heartbeat rather than per substep, and staggered across four frames on top of that. Training
		-- DUMMIES need one too: soft contact gives each side only its own half, so a dummy that resolves
		-- nothing is a dummy nothing can shove -- you would slow against it and it would not move.
		frameCount += 1
		for i, b in bots do
			if not isGhost(b)
				and (#b.peers == 0 or (frameCount + i) % PEERS_REBUILD_EVERY == 0) then
				b.peers = BotContact.peers(b.layer, b.inst)
			end
		end
		readGates()
		local first = bots[1]
		local fixedDt = (first.inst.stats.FixedDt or (1 / 60)) / (first.simEvery or 1)
		accumulator = math.min(accumulator + dt, fixedDt * MAX_TICKS_PER_FRAME)
		local stepped = false
		while accumulator >= fixedDt do
			accumulator -= fixedDt
			stepped = true
			stepIndex += 1
			for i, b in bots do
				if not isGhost(b) then
					-- Half-rate bots run every simEvery'th global step, phase-spread by index so the
					-- per-frame cost stays flat instead of alternating heavy/light frames.
					local every = b.simEvery or 1
					if every <= 1 or (stepIndex + i) % every == 0 then
						stepBot(b)
						b.steppedNow = true
					end
				end
			end
		end
		-- Ghosts advance once per Heartbeat with real dt: kinematics have no stability to protect,
		-- and one cheap step replaces up to MAX_TICKS_PER_FRAME sim steps.
		if ghosts then
			for _, b in bots do
				if ghosts[b.layer] then
					ghostStep(b, dt)
				end
			end
		end
		local now = os.clock()
		if stepped then
			-- The sim reached `accumulator` seconds ago, not now: that is what the pose describes and
			-- what every pose written this frame is stamped with (see writeBot). One clock read for the
			-- whole grid — every bot stepped to the same instant.
			local simNow = workspace:GetServerTimeNow() - accumulator
			for _, b in bots do
				-- A ghost's pose goes to nobody by definition (zero recipients is what MADE it a
				-- ghost). A half-rate bot that did not step this frame is skipped too: re-publishing
				-- its old pose under a fresh stamp would read as a stutter on every client.
				if b.steppedNow and not isGhost(b) then
					writeBot(b, simNow)
				end
				b.steppedNow = nil
			end
		end
		for _, b in bots do
			if not b.locked and not isGhost(b) and castLiveByLayer[b.layer]
				and #b.abilities > 0 and now >= b.nextCast then
				-- A muted field still boosts itself back into the race; it just fires nothing at anyone.
				local muted = mutedByLayer[b.layer] == true
				-- Not mid-corner. A boost spent in a bend is mostly scrubbed off by the turn, and a
				-- cast animation while cornering is where a bot looks least like it is driving. Waiting
				-- for the road to straighten costs a second and reads as deliberate.
				local mind = b.mind
				if mind and math.abs(mind.bend) > CAST_MAX_BEND then
					b.nextCast = now + CAST_CORNER_RETRY
					continue
				end
				-- PICK one off the rack. A targeted ability is aimed at the nearest ENEMY (its own
				-- nearest-target pick would happily hit a teammate in a 2v2); with nobody in range it is
				-- skipped rather than cast at nothing — and the bot falls through to a self-cast it can
				-- still use, which is the whole reason a rack beats a single ability. The enemy is
				-- resolved at most once per bot per frame, not once per candidate.
				-- A ghosted bot (respawning, stopped, wrong way) fires nothing through its ghost.
				if b.inst.kartModel:GetAttribute(KartGhostConfig.GhostedAttr) == true then
					b.nextCast = now + 1
					continue
				end
				local victimId, victimDist, victimPos = nearestEnemy(b, BotConfig.TargetRange)
				local rivalry = BotConfig.Rivalry
				local layerProfile = profileByLayer[b.layer]
				local rivalNear = rivalry.Enabled and not (layerProfile and layerProfile.rivalry == false)
					and victimId ~= nil and victimDist <= rivalry.NearStuds
				local level = (mind and mind.tier and mind.tier.level) or 0.5
				local aggression = rivalry.MinAggression + (1 - rivalry.MinAggression) * level
				local threatened = false
				if rivalNear and victimPos then
					local st = b.inst.state
					local fwd = MathUtil.forwardFromYaw(st.yaw)
					local rel = victimPos - st.position
					threatened = victimDist <= rivalry.ThreatStuds and rel.X * fwd.X + rel.Z * fwd.Z < 0
				end
				local chosen: { id: string, targeted: boolean, range: number, readyAt: number }? = nil
				local withheld = withheldByLayer[b.layer]
				local ramming = mind ~= nil and now < mind.ramUntil
				-- A boost is saved for a ram while a human rival is near and this bot still has strikes on them.
				local spent = mind and mind.ledger and victimId and mind.ledger[victimId]
				local holdRam = mind ~= nil and mind.strikeRam and mind.strikeAggression > 0 and rivalNear
					and victimId ~= nil and victimId > 0 and not (spent and spent.count >= mind.strikeBudget)
				local chasing = mind ~= nil and (mind.form or 1) >= BotConfig.ChaseCast.MinForm
				-- Pass 0 fires a boost into a lined-up ram, pass 1 defends against a rival closing from behind,
				-- pass 2 boosts a chasing bot back to its station, pass 3 attacks a rival in range, pass 4 takes
				-- anything usable (a chase boost is saved for a chase). A withheld ability is skipped WITHOUT
				-- burning a cooldown.
				for pass = 0, 4 do
					if (muted and pass ~= 2) or (pass == 0 and not ramming) or (pass == 1 and not threatened)
						or (pass == 2 and not chasing) or (pass == 3 and not rivalNear) then
						continue
					end
					for _, entry in b.abilities do
						if now < entry.readyAt or (withheld and withheld[entry.id]) then
							continue
						end
						if entry.targeted and (not victimId or victimDist > entry.range) then
							continue
						end
						local ram = BotConfig.Racecraft.RamAbilities[entry.id] == true
						local chaseBoost = BotConfig.ChaseCast.Abilities[entry.id] == true
						if (pass == 0 and not ram) or (pass == 1 and not rivalry.Defensive[entry.id])
							or (pass == 2 and not chaseBoost) or (pass == 3 and not entry.targeted)
							or (pass == 4 and ((ram and holdRam) or (chaseBoost and not chasing))) then
							continue
						end
						chosen = entry
						break
					end
					if chosen then
						break
					end
				end
				if not chosen then
					b.nextCast = now + (if rivalNear then rivalry.RetrySeconds else 1)
					continue
				end
				local pickCast = chosen :: { id: string, targeted: boolean, range: number, readyAt: number }
				-- Respect the ability's DECLARED cooldown (BotConfig.CastFloor is just a floor), so bots
				-- don't spam abilities with effectively no cooldown.
				local cfg = AbilityConfigs.get(pickCast.id)
				local declared = (cfg and (cfg.BaseCooldown or cfg.Cooldown)) or BotConfig.CastFloor
				-- A mode may cap what it will wait for: see Profile.castCooldownCap. The floor still
				-- wins underneath, so a cap can never turn a bot into a machine gun.
				local cap = (profileByLayer[b.layer] or {}).castCooldownCap
				if type(cap) == "number" and cap > 0 then
					declared = math.min(declared, cap)
				end
				-- The cap is what the MODE will wait for; the scale below is the bot tax on top of it, so a
				-- capped ability still isn't cast at a player's own cadence.
				declared *= BotConfig.CastCooldownScale
					* (BotConfig.CastCooldownPerAbility[pickCast.id] or 1)
				-- THE TIER IS READ HERE TOO, not just in the driving. Two players in the same kart are
				-- mostly told apart by what they do with their abilities, so a better bot is back on the
				-- button sooner (Tier.castScale). Read off the HONEST tier, never the governed copy: a
				-- bot easing off should not also stop using the thing the player is meant to see.
				local scale = (b.mind and b.mind.tier and b.mind.tier.castScale) or 1
				local cd = math.max(BotConfig.CastFloor, declared) * scale
				-- Jitter so a grid doesn't fire on one shared beat, which is the cadence tell.
				cd += rollRange(BotConfig.CastJitter)
				local rivalScale = if rivalNear then 1 - (1 - rivalry.NearCastScale) * aggression else 1
				if rivalNear then
					cd *= 1 - (1 - rivalry.NearCooldownScale) * aggression
				end
				-- Two clocks: this ability's own recharge, and the bot's floor between ANY two casts, so
				-- a full rack is spent as a driver would spend it rather than dumped in one corner.
				pickCast.readyAt = now + cd
				-- Jittered too: two bots whose racks happen to drift into step would otherwise stay
				-- there, both held by the same fixed floor between casts.
				b.nextCast = now + (BotConfig.CastFloor * scale + rollRange(BotConfig.CastJitter) * 0.5) * rivalScale
				-- OFF the Heartbeat. forceActivate runs the ability's server half AND multicasts to
				-- every client; doing that inline made the frame a bot cast on measurably longer than
				-- the frames around it, which is exactly the hitch "it spikes when they use abilities"
				-- describes. Nothing below the cast depends on its result.
				local ownerId, abilityId = b.ownerId, pickCast.id
				local aimId = if pickCast.targeted then victimId else nil
				task.spawn(function()
					pcall(AbilityService.forceActivate, ownerId, abilityId,
						if aimId then { forcedVictimId = aimId } else nil)
				end)
				stampBotAbility(b)
				-- One cast per frame across the whole grid: a packed match can't fire N casts (each a
				-- multicast + ability logic + VFX) in a single frame and hitch the server/clients.
				break
			end
		end

		local spent = os.clock() - frameStart
		perf.frames += 1
		perf.total += spent
		perf.bots = #bots
		perf.racers = racing
		if spent > perf.peak then
			perf.peak = spent
			perf.peakAt = os.clock()
			perf.peakBots = #bots
		end
	end)
end

-- Rolling cost of the bot loop. `mean`/`peak` are milliseconds of SERVER frame time spent driving
-- bots — the number that decides whether bots are worth moving anywhere else.
-- Live sim position of a layer's field, for MatchStreaming's spectator focus: the watched bot if
-- given (negative OwnerUserId), else the layer's first live bot. The server kart models are PARKED
-- far off the arena (Lifecycle/Spawn), so this is the only server-side source of where a bot-only
-- race actually is.
function BotDriver.fieldPosition(layer: string, watchedUserId: number?): Vector3?
	local fallback: Vector3? = nil
	for _, b in bots do
		if b.layer == layer and b.inst.kartModel.Parent then
			local pos = b.inst.state.position
			if watchedUserId and b.inst.kartModel:GetAttribute("OwnerUserId") == watchedUserId then
				return pos
			end
			fallback = fallback or pos
		end
	end
	return fallback
end

function BotDriver.perf(): { frames: number, mean: number, peak: number, peakAgo: number, peakBots: number, bots: number, racers: number, dummies: number }
	return {
		frames = perf.frames,
		mean = if perf.frames > 0 then (perf.total / perf.frames) * 1000 else 0,
		peak = perf.peak * 1000,
		peakAgo = if perf.peakAt > 0 then os.clock() - perf.peakAt else -1,
		peakBots = perf.peakBots,
		bots = perf.bots,
		racers = perf.racers,
		dummies = perf.bots - perf.racers,
	}
end

function BotDriver.resetPerf()
	perf.frames, perf.total, perf.peak, perf.peakAt, perf.peakBots = 0, 0, 0, 0, 0
end

-- Pace this layer's bots off the live standings (Match wires this to LapTracker.onStandings). One
-- reference — the best HUMAN — and each bot is moved toward the form its own target gap asks for.
-- Never a hard set: BotGovernor slews, so the band's result shows and the band itself doesn't.
function BotDriver.pace(layer: string, standings: { BotGovernor.Standing })
	local base = profileByLayer[layer]
	if not (base or concededByLayer[layer]) then
		return
	end
	local reference = BotGovernor.reference(standings)
	if not reference then
		return -- nobody human to pace against (a bot-only sim): everyone drives their own tier
	end
	local lapsById: { [number]: number } = {}
	local leadLaps = 0
	for _, s in standings do
		if s.lapsDone then
			lapsById[s.userId] = s.lapsDone
			leadLaps = math.max(leadLaps, s.lapsDone)
		end
	end
	-- The reference human's side, so a bot knows whether it is meant to be leading the player round
	-- (a teammate showing the line) or pressuring them (an opponent).
	local refKart: Model? = nil
	local refBest = -math.huge
	local humanTeam: { [number]: string } = {}
	for uid, laps in lapsById do
		if uid > 0 then
			local kart = MatchScene.findByOwner(uid)
			local team = kart and kart:GetAttribute("TeamId")
			humanTeam[uid] = if typeof(team) == "string" then team else "FFA"
			if laps >= refBest then
				refBest = laps
				refKart = kart
			end
		end
	end

	local now = os.clock()
	local dt = now - (lastPaceAt[layer] or now)
	lastPaceAt[layer] = now

	-- HOW THE PLAYER IS ACTUALLY DOING, asked every poll: daylight opening on the best bot means the
	-- rating this grid was rolled for was too low, and the chase is lifted for the rest of the race.
	-- Quantised like the concession band is -- a derived profile rebuilt 20 times across a race, not
	-- several times a second.
	local pressure = pressureByLayer[layer]
	if not pressure then
		pressure = BotGovernor.newPressure()
		pressureByLayer[layer] = pressure
	end
	local bestBot = BotGovernor.bestBot(standings)
	if base ~= nil and bestBot ~= nil and base.pressure ~= false then
		local gap = reference - bestBot
		local step = math.round(BotGovernor.readPressure(pressure, gap, dt) * 20) / 20
		if pressureStepByLayer[layer] ~= step then
			pressureStepByLayer[layer] = step
			if step > 0 then
				pressedByLayer[layer] = BotGovernor.pressed(base, step)
			else
				pressedByLayer[layer] = nil
			end
			-- On the change AND on a clock: the step is quantised to 0.05, so a human steadily pulling
			-- away walks it down a notch at a time and prints a line for each -- several a second, all
			-- saying the same thing. This is a readout, not an event log.
			local now = os.clock()
			if now - (pressureLoggedAt[layer] or 0) >= PRESSURE_LOG_PERIOD then
				pressureLoggedAt[layer] = now
				Log.printf("[BotDriver] %s pressure %.2f (human %.2f laps up on the best bot)", layer, step, gap)
			end
		end
	end

	-- The conceded profile still wins: a lesson-first mode handing the race over must not be pressed
	-- back into chasing.
	local profile = concededByLayer[layer] or pressedByLayer[layer] or base
	if not profile then
		return
	end
	-- Over the last LateRaceFadeShare of the race the CHASE eases to neutral on the leader's progress, so the
	-- finish is driven; easing off stays, or the last lap is a bot's breakaway. A concession keeps its own band.
	local fade = 1
	local goal = refKart and refKart:GetAttribute("LapGoal")
	if profile.lateFade ~= false and not concededByLayer[layer] and typeof(goal) == "number" and goal > 0 then
		fade = math.clamp((goal - leadLaps) / (goal * BotConfig.LateRaceFadeShare), 0, 1)
	end
	for _, b in bots do
		local mind = b.mind
		if b.layer ~= layer or not mind or b.home then
			continue
		end
		local laps = lapsById[b.ownerId]
		if not laps then
			continue -- not on the board yet (a bot that just spawned); leave it on its own tier
		end
		-- Pace against the NEAREST rival human: pacing off the best one parked a bot beside a friend out
		-- front and held it 50-100 studs clear of the human actually racing it.
		local enemyRef: number?, allyRef: number? = nil, nil
		for uid, team in humanTeam do
			local humanLaps = lapsById[uid]
			if team == "FFA" or team ~= b.teamId then
				if not enemyRef or math.abs(humanLaps - laps) < math.abs(enemyRef - laps) then
					enemyRef = humanLaps
				end
			elseif not allyRef or math.abs(humanLaps - laps) < math.abs(allyRef - laps) then
				allyRef = humanLaps
			end
		end
		local isAlly = enemyRef == nil
		local botReference = enemyRef or allyRef or reference
		local target = BotGovernor.targetGap(profile, isAlly, b.gapJitter, b.ownerId)
		local want = BotGovernor.targetForm(profile, laps - botReference, target)
		if want > 1 then
			want = 1 + (want - 1) * fade * (if isAlly then profile.allyChaseScale or 1 else 1)
		end
		mind.form = BotGovernor.approach(mind.form, want, profile, dt)
		b.governed = true
		b.paceAlly = isAlly
	end
end

-- Hand this layer's race to the player, GRADUALLY. `progress` is how far through the sudden-death
-- window the race is (0..1); nil drops the band. Raised by Match while overtime runs, so a
-- lesson-first mode (the tutorial) can put the win where it teaches something.
-- The band is blended in over the window's startAt..fullAt rather than switched on at the banner: the
-- field races the sudden-death lap honestly and only conceded it on the run to the line. A switch
-- thrown at the banner is what "they literally froze" looks like from the driver's seat.
-- NOT a result override — this moves where each bot is TRYING to sit, and a player who spins on the
-- last lap still loses it.
-- A no-op for every mode whose profile defines no band, which is every mode with humans on the far
-- side: their sudden death is decided by driving, and nothing here touches it.
function BotDriver.concede(layer: string, progress: number?)
	local profile = profileByLayer[layer]
	local band = profile and profile.overtime
	-- typeof, not truthiness: this runs inside Match's race loop, where a throw does not fail the
	-- CONCESSION, it fails the RACE — one was ended at the overtime banner by a caller still passing
	-- the boolean this took before it took a progress fraction. Anything that isn't a number reads as
	-- "no band", which is the mode's own pacing and always a safe answer.
	if not (profile and band) or typeof(progress) ~= "number" then
		concededByLayer[layer] = nil
		concedeStepByLayer[layer] = nil
		return
	end
	local startAt = band.startAt or 0
	local span = math.max((band.fullAt or 1) - startAt, 1e-3)
	local strength = math.clamp((progress - startAt) / span, 0, 1)
	-- Quantised, so a 10Hz caller rebuilds this a handful of times across the window instead of 300.
	local step = math.round(strength * 20) / 20
	if concedeStepByLayer[layer] == step then
		return
	end
	local merged = table.clone(profile)
	-- Stage 1 in full, from the banner: it costs nothing to look at, and stage 2 cannot make up what
	-- a still-pressing bot gains while it waits its turn.
	for key, value in (band.hold or {}) :: { [string]: any } do
		(merged :: any)[key] = value
	end
	-- Stage 2 blended on top of stage 1's result, so the two never fight over a shared field.
	for key, value in (band.concede or {}) :: { [string]: any } do
		local from = (merged :: any)[key]
		if typeof(from) == "number" and typeof(value) == "number" then
			(merged :: any)[key] = from + (value - from) * step
		end
	end
	concedeStepByLayer[layer] = step
	concededByLayer[layer] = merged
end

-- Start filling the real-identity pool. Call as EARLY as a match knows it will have bots (Match.new,
-- which is minutes of voting + selection before the grid): the pool is web-backed, spawning never
-- waits on it, and a bot that spawns before it is warm silently falls back to a generated name.
-- Yield until the identity pool can name `count` bots, or `timeout` seconds pass. Only worth calling
-- off the critical path: a grid never waits for this (BotPersona falls back to a generated handle),
-- but anything that shows the field BEFORE it spawns — the map vote — would rather have real accounts
-- than be a second earlier.
function BotDriver.awaitIdentities(count: number, timeout: number)
	local deadline = os.clock() + timeout
	BotIdentity.refill()
	while BotIdentity.poolSize() < count and os.clock() < deadline do
		task.wait(0.2)
	end
end

-- The rating the next grid on this layer is built for (Round/Bots/BotSkill). Set BEFORE the personas
-- are rolled -- reserveGrid or spawnOnPads, whichever comes first -- because the tier is drawn around
-- it at roll time and never revisited: a bot's skill is what it turned up with.
function BotDriver.setSkill(layer: string, skill: number?, strongKit: boolean?)
	skillByLayer[layer] = skill
	strongByLayer[layer] = strongKit
end

-- The abilities this layer's bots may not carry. A bot whose whole rack is banned simply races
-- without one, which is the same thing that happens to it in a mode with no abilities at all.
function BotDriver.setBans(layer: string, ids: { string }?)
	bansByLayer[layer] = ids
end

-- Roll this layer's field EARLY and hold it, returning one row per bot for whoever wants to show the
-- grid before it exists. That caller is the map vote (VoteSession): a bot that is going to race gets
-- to vote, and it can only do that if it already has the name and face it will wear. addBot takes
-- these in spawn order, so the ballot and the grid are the same racers rather than two rolls that
-- happen to be the same size.
--
-- Idempotent per layer: calling it again with the same count returns what is already held.
function BotDriver.reserveGrid(layer: string, count: number, modeId: string?, skill: number?): { { user: string, display: string, userId: number? } }
	local profile = BotConfig.profileFor(modeId)
	profileByLayer[layer] = profile
	skillByLayer[layer] = skill
	local queued = reservedByLayer[layer]
	if not queued then
		queued = {}
		reservedByLayer[layer] = queued
	end
	for _ = #queued + 1, count do
		table.insert(queued, BotPersona.roll(profile.tiers, profile.abilities, skill, strongByLayer[layer]))
	end
	local out: { { user: string, display: string, userId: number? } } = {}
	for _, persona in queued do
		table.insert(out, { user = persona.user, display = persona.display, userId = persona.realUserId })
	end
	return out
end

-- The rescue plane this layer's map hands its players (Match, off MapInstance.getFallRescueY). Bots
-- read the same one so a map with an authored KillPlane catches them where it catches a player.
function BotDriver.setMapFallY(layer: string, y: number?)
	if typeof(layer) == "string" and layer ~= "" then
		mapFallYByLayer[layer] = y
	end
end

function BotDriver.prewarm()
	BotIdentity.refill()
end

-- Bot-only isolation match: bots lined up across the start (around `base`) facing checkpoint 1 and
-- driving the track immediately.
function BotDriver.spawnMatch(layer: string, count: number, base: CFrame, checkpoints: { Vector3 }?, roadPath: RoadPath.Path?)
	profileByLayer[layer] = BotConfig.profileFor(nil)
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
function BotDriver.spawnOnPads(layer: string, pads: { BasePart }, fromIndex: number, count: number, lock: boolean, checkpoints: { Vector3 }?, teamIds: { string }?, roadPath: RoadPath.Path?, modeId: string?): number
	-- Set BEFORE the first addBot: the profile decides which skill tiers this mode may roll and how
	-- tightly BotDriver.pace will hold the field to the player.
	profileByLayer[layer] = BotConfig.profileFor(modeId)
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
	-- The race truly starts at GO (release), not when the locked grid was built. Push the first cast
	-- CastGrace seconds past now so bots aren't flinging abilities the instant the lights go.
	--
	-- Re-baselined here rather than left at whatever spawn set, because the grid can sit locked for a
	-- long countdown — but each bot's OWN offset is added back on, or this would do the very thing the
	-- stagger exists to prevent and re-align the whole field on one instant.
	local now = os.clock()
	local castFloor = now + BotConfig.CastGrace
	castLiveByLayer[layer] = true
	table.clear(strikeLedgerFor(layer))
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
			local opening = castFloor + b.castOffset
			b.nextCast = math.max(b.nextCast, opening)
			for i, entry in b.abilities do
				entry.readyAt = math.max(entry.readyAt, opening + (i - 1) * BotConfig.RackStagger)
			end
			stampBotAbility(b) -- the opening wait, as the drivers' own row shows it
			-- Each bot keeps the burnout for its own reaction time past GO, then drops the brake — the
			-- sim pays that out as a launch kick. A grid that all leaves on the same frame is a grid of
			-- bots; this is also where the tiers first separate.
			local mind = b.mind
			if mind then
				local delay = mind.tier.launchDelay
				mind.launchAt = now + delay.Min + math.random() * (delay.Max - delay.Min)
			end
		end
	end
end

-- Hold a set of abilities off this layer's bots, or release them (nil / empty). The tutorial uses it
-- to keep the disruptive half of the roster away from a player who has not been taught an answer yet.
-- Only the bots' OWN casts are gated; forceActivate still lands, which is what lets the shield lesson
-- fire the very magnet this is otherwise holding back.
function BotDriver.withholdAbilities(layer: string, ids: { string }?)
	if not ids or #ids == 0 then
		withheldByLayer[layer] = nil
		return
	end
	local set: { [string]: boolean } = {}
	for _, id in ids do
		set[id] = true
	end
	withheldByLayer[layer] = set
end

-- Silence every bot on a layer, whatever its rack. nil/false clears it.
function BotDriver.muteAbilities(layer: string, muted: boolean?)
	mutedByLayer[layer] = if muted then true else nil
end

-- Race over: bots stop casting abilities at once (they keep driving/posing so the podium can pose the
-- winners) — call this when the race ends, before the PostRace showcase.
function BotDriver.stopCasting(layer: string)
	castLiveByLayer[layer] = nil
	withheldByLayer[layer] = nil
	mutedByLayer[layer] = nil
end

-- PODIUM. Stop driving and HOLD this pose. stepBot rewrites rootPart.CFrame from `state` every step,
-- so a PivotTo from outside is gone by the next frame — which is why a bot kart never reached its
-- showcase Spot while the human karts (frozen client-side) did. The pose goes into the state the sim
-- writes FROM, and the bot is locked so nothing steers it off again. False = no such bot (a human).
function BotDriver.parkAt(ownerId: number, cf: CFrame): boolean
	for _, b in bots do
		if b.ownerId == ownerId then
			local st = b.inst.state
			local _, yaw = cf:ToOrientation()
			st.position = cf.Position
			st.yaw = yaw
			st.velDirAngle = yaw
			st.velocity = 0
			st.verticalVel = 0
			st.airHorizontalVel = nil
			st.boostTimer = 0
			st.boostMagnitude = 0
			b.pushAngle = nil
			-- A locked pilot never re-tracks, so last round's node, anchor and progress would drive the next
			-- round's recoveries: a no-progress or fall check teleported the bot back to where it was.
			local path = nodePathByLayer[b.layer]
			local idx = if path and #path.positions > 0 then RoadPath.nearestIndex(path, cf.Position) else nil
			if b.mind and idx then
				b.mind.nodeIdx = idx
			end
			b.lastRoadCF = cf
			b.lastRoadIdx = idx
			b.progressIdx = 0
			b.progressTick = 0
			b.stuck = 0
			b.offRoad = 0
			b.wedges = 0
			b.wedgeAt = nil
			b.ghostWp = nil
			Effects.clear(b.inst.kartModel)
			b.locked = true
			b.inst.kartModel:SetAttribute("Parked", true)
			return true
		end
	end
	return false
end

-- The racing line and the index this bot last drove on it; read at wreck time, before the fling moves it.
function BotDriver.roadAnchor(ownerId: number): (any, number?)
	for _, b in bots do
		if b.ownerId == ownerId then
			return nodePathByLayer[b.layer], b.lastRoadIdx
		end
	end
	return nil, nil
end

-- `target` is where it wrecked on the road (KartHealthService); without one it goes back to its anchor.
function BotDriver.respawn(ownerId: number, speed: number, target: CFrame?): boolean
	for _, b in bots do
		if b.ownerId == ownerId then
			local path = nodePathByLayer[b.layer]
			if target and path then
				local from = b.lastRoadIdx or RoadPath.nearestIndex(path, target.Position)
				local idx = RoadPath.advance(path, target.Position, from, 2, 4)
				if b.mind then
					b.mind.nodeIdx = idx
				end
				b.lastRoadIdx = idx
				b.lastRoadCF = target
				placeBot(b, target)
			else
				recoverToTrack(b)
			end
			b.inst.state.velocity = speed
			return true
		end
	end
	return false
end

-- Training test DUMMIES: permanently-locked bots that hold a HOME pose. A locked bot already runs
-- the sim + Effects.apply every step, so it sits still yet reacts to abilities cast on it
-- (knockback/fling/slow/…); it never drives, casts, or releases. TrainingDummyService places them and
-- calls resetDummy once a dummy's been knocked around or abandoned. Returns the kart Models.
--
-- On MatchLayer.TRAINING, the layer the training player is on -- NOT the lobby's "". A kart is
-- PersistentPerPlayer, so MatchStreaming only guarantees it reaches the players on its own layer;
-- dummies on "" were pinned to nobody and reached the training area on distance streaming alone.
-- Sharing the layer also makes them collide (MatchLayer.collides is exact) and puts the casts aimed
-- at them on the layer that hears them (MatchLayer.hears likewise).
function BotDriver.spawnDummies(specs: { { cf: CFrame, kartId: string? } }): { { model: Model, home: CFrame } }
	ensureRunning()
	local out: { { model: Model, home: CFrame } } = {}
	for _, s in specs do
		local bot = addBot(MatchLayer.TRAINING, s.cf, true, "FFA", s.cf, s.kartId)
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
			b.pushAngle = nil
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
				local angle = math.atan2(u.Z, -u.X) -- sim forward = (-cos, 0, sin)
				st.velDirAngle = angle
				b.pushAngle = angle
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
				b.pushAngle = nil -- this one turns the chassis; a held shove line would fight it
			end
			return
		end
	end
end

function BotDriver.despawnDummy(ownerId: number)
	local kept: { Bot } = {}
	for _, b in bots do
		if b.ownerId == ownerId then
			BotPersona.release(b.persona)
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

-- The racer bots on `layer` (training dummies, which carry a `home`, excluded). Match reads this
-- straight after the grid is built: the ids go into its teams and its lap tracker, which is what puts
-- a bot side on the scoreboard with a real result instead of a placeholder row.
export type RosterEntry = {
	ownerId: number,
	kartId: string,
	teamId: string,
	name: string,
	user: string,
	avatarId: number, -- the real account behind the name, 0 if generated (see DisplayName.avatarIdFor)
	tier: string,
}

--- Something is about to land at `pos`: every racing bot near it holds a line away for a beat. The
--- pilot cannot see a bomb -- BotHazards indexes rocks, which do not move -- so this is the whole of
--- the AI's answer to a raid, and it is deliberately a flinch rather than a solve.
function BotDriver.scatter(layer: string, pos: Vector3, radius: number)
	local reach = radius + BOMB_SHY_REACH
	for _, b in bots do
		if b.layer ~= layer or not b.mind or b.locked or b.home then
			continue
		end
		local state = b.inst.state
		local d = pos - state.position
		if math.abs(d.Y) > BOMB_SHY_HEIGHT then
			continue
		end
		local fwd = MathUtil.forwardFromYaw(state.yaw)
		local along = d.X * fwd.X + d.Z * fwd.Z
		-- Only what is IN FRONT of it: swerving away from a crater it has already passed is a bot
		-- steering at nothing, and on a narrow road that is how one ends up in the scenery.
		if along < 0 or along > reach then
			continue
		end
		local lat = d.X * -fwd.Z + d.Z * fwd.X
		if math.abs(lat) > reach then
			continue
		end
		BotPilot.shy(b.mind, if lat >= 0 then -1 else 1, BOMB_SHY_STUDS, BOMB_SHY_SECONDS)
	end
end

function BotDriver.roster(layer: string): { RosterEntry }
	local out: { RosterEntry } = {}
	for _, b in bots do
		if b.layer == layer and not b.home then
			table.insert(out, {
				ownerId = b.ownerId,
				kartId = b.kartId,
				teamId = b.teamId,
				name = if b.persona then b.persona.display else "Racer",
				user = if b.persona then b.persona.user else "",
				avatarId = (b.persona and b.persona.realUserId) or 0,
				tier = if b.persona then b.persona.tier.id else "none",
			})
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
			BotPersona.release(b.persona)
			KartService:DestroyBotKart(b.inst)
		else
			table.insert(kept, b)
		end
	end
	bots = kept
	-- The sim step points Wallcast at whichever bot kart it stepped last; that reference outlives the
	-- kart it names. The next stepped bot re-claims it.
	Wallcast.clearCurrentKart()
	waypointsByLayer[layer] = nil
	nodePathByLayer[layer] = nil
	BotHazards.clear(layer)
	roadReachByLayer[layer] = nil
	fallYByLayer[layer] = nil
	mapFallYByLayer[layer] = nil
	castLiveByLayer[layer] = nil
	withheldByLayer[layer] = nil
	mutedByLayer[layer] = nil
	profileByLayer[layer] = nil
	skillByLayer[layer] = nil
	strongByLayer[layer] = nil
	bansByLayer[layer] = nil
	-- Personas reserved for a grid that never spawned (a match called off during the vote) hold an
	-- account out of the identity pool until they are handed back.
	for _, persona in reservedByLayer[layer] or {} do
		BotPersona.release(persona)
	end
	reservedByLayer[layer] = nil
	concededByLayer[layer] = nil
	concedeStepByLayer[layer] = nil
	pressedByLayer[layer] = nil
	pressureByLayer[layer] = nil
	pressureStepByLayer[layer] = nil
	lastPaceAt[layer] = nil
	strikeLedgerByLayer[layer] = nil
	stopIfEmpty()
end

-- Destroy the bots on every layer `pred` accepts, each through the full clearLayer teardown (its
-- waypoints, reserved personas and pace state go with it). The scoped form exists because the debug
-- SIM races share a server with real ones: clearAll there took every live match's grid down with them,
-- and a match that loses its bots is a match that calls itself abandoned.
function BotDriver.clearLayersWhere(pred: (layer: string) -> boolean)
	local layers: { [string]: true } = {}
	for _, b in bots do
		if pred(b.layer) then
			layers[b.layer] = true
		end
	end
	for layer in layers do
		BotDriver.clearLayer(layer)
	end
end

function BotDriver.clearAll()
	if conn then
		conn:Disconnect()
		conn = nil
	end
	for _, b in bots do
		BotPersona.release(b.persona)
		KartService:DestroyBotKart(b.inst)
	end
	bots = {}
	Wallcast.clearCurrentKart()
	table.clear(waypointsByLayer)
	table.clear(nodePathByLayer)
	table.clear(roadReachByLayer)
	table.clear(fallYByLayer)
	table.clear(mapFallYByLayer)
	table.clear(castLiveByLayer)
	table.clear(withheldByLayer)
	table.clear(mutedByLayer)
	table.clear(profileByLayer)
	table.clear(skillByLayer)
	table.clear(strongByLayer)
	table.clear(bansByLayer)
	for _, queued in reservedByLayer do
		for _, persona in queued do
			BotPersona.release(persona)
		end
	end
	table.clear(reservedByLayer)
	table.clear(concededByLayer)
	table.clear(concedeStepByLayer)
	table.clear(pressedByLayer)
	table.clear(pressureByLayer)
	table.clear(pressureStepByLayer)
	table.clear(lastPaceAt)
	accumulator = 0
end

return BotDriver
