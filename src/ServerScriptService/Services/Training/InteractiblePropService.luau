--@title: InteractiblePropService
--[[@description:
	"Interactible" knock-props (Box / Barrel / Cone / Wheel) — a separate system from the
	BounceBall balls. Discovered purely by TAG applied in Studio (PropBox / PropBarrel /
	PropCone / PropWheel) so you pick exactly which props are live; tag the Model (welded into one
	rigid assembly) or a single part.

	Lives in two places: the training area (one fixed set, up for the session) and inside RACE MAPS,
	where a prop is PER MATCH: matches sharing one arena clone each get their OWN copy of the
	authored set (MapInstance lifts the originals into a stash at load and hands out copies), so
	knocking a barrel over is something only your race sees. Each prop is scoped to its layer, so it
	only ever answers to the karts racing in ITS match, and registration is undone when the copy
	goes: without that, every round's props stayed in the scan lists for the life of the server.

	Setup: each prop is unanchored, welded into one assembly, dropped into the kart-passthrough
	collision group (karts drive THROUGH), given per-kind physics, and stamped with a runtime
	knock tag on its drive part.

	Knock: applied on the DRIVER's own machine (KartKnockController), same as the balls — the kart
	sim runs locally, so a client kick is instant instead of a server round-trip (server-owning +
	kicking here is what made the props feel delayed). This service hands a prop's network
	ownership to the nearest driver (+ a `KnockOwner` userId attr) and returns a prop home once
	it's been knocked and left at rest. Props live in Workspace (not synced).
]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local CollectionService = game:GetService("CollectionService")
local ServerScriptService = game:GetService("ServerScriptService")

local KartCollisionGroups = require(ServerScriptService.Services.KartService.Physics.Groups)
local KartRegistry = require(ServerScriptService.Services.KartService.Registry)
local PhysicsGuard = require(ServerScriptService.Services.Core.PhysicsGuard)
local MatchScene = require(game:GetService("ReplicatedStorage").Scripts.MatchScene)
local MatchLayer = require(game:GetService("ReplicatedStorage").Scripts.MatchLayer)
local Effects = require(game:GetService("ReplicatedStorage").Scripts.Abilities.Util.Effects)
local Karts = require(game:GetService("ReplicatedStorage").Scripts.Abilities.Util.Karts)
local KartDamage = require(game:GetService("ReplicatedStorage").Scripts.Abilities.Util.KartDamage)
local KartHealthConfig = require(game:GetService("ReplicatedStorage").Config.KartHealthConfig)
local Log = require(game:GetService("ReplicatedStorage").Scripts.Log)
local TutorialConfig = require(game:GetService("ReplicatedStorage").Config.TutorialConfig)

local InteractiblePropService = {}

local OWNER_ATTR = "KnockOwner"

-- Explosive-barrel detonation (the ExplosiveBarrel kind only). ANY kart contact starts a fuse; it
-- keeps rolling from the client kick, then blows: AoE fling/tumble/stun + a DetonatedAt stamp the
-- client (ExplosiveBarrelController) plays the boom off, then it respawns.
local BLAST_RADIUS = 34
local FLING_OUT = 48
local FLING_UP = 58
local TUMBLE_RATE = math.rad(540)
local TUMBLE_SECONDS = 1.5
local STUN_SECONDS = 0.6
local CONTACT_PAD = 3
local VERT_PAD = 6
local FUSE_SECONDS = 0.8
local BOOM_RESPAWN = 8
local DETONATE_INTERVAL = 0.1
local KICK_SPEED = 24 -- horizontal studs/sec a barrel picks up from a whack
local KICK_RISE = 12 -- ...gained since the last sample, so one already rolling doesn't re-fuse
local KICK_RANGE = 45 -- a kart must be this close for the kick to be a kart's
local MAX_SWEEP = 200 -- a step longer than this is a respawn/teleport, not a drive-through

type Kind = {
	tag: string, -- Studio discovery tag
	knockTag: string, -- runtime tag stamped on the drive part; the client kicks by this
	physics: PhysicalProperties,
	returnIdle: number, -- seconds at rest + displaced before it returns home
	homeThreshold: number, -- studs from home (XZ) past which it counts as displaced
	checkTilt: boolean, -- also return it if knocked over
	fallBelow: number, -- studs below home Y ⇒ fell out of the world
	explosive: boolean?, -- detonates on a hard hit instead of just rolling
	drag: { factor: number, seconds: number }?, -- costs the kart that hits it some speed
}

local KINDS: { Kind } = {
	{
		tag = "PropBox",
		knockTag = "KnockBox",
		physics = PhysicalProperties.new(0.7, 0.5, 0.2, 1, 1), -- solid, thuddy, little bounce
		returnIdle = 10, homeThreshold = 25, checkTilt = false, fallBelow = 60,
	},
	{
		tag = "PropBarrel",
		knockTag = "KnockBarrel",
		physics = PhysicalProperties.new(0.6, 0.3, 0.25, 1, 1), -- lighter + low friction → rolls
		returnIdle = 10, homeThreshold = 25, checkTilt = false, fallBelow = 60,
	},
	{
		tag = "PropCone",
		knockTag = "KnockCone",
		physics = PhysicalProperties.new(0.8, 0.7, 0.05, 1, 1), -- light, no bounce, tumbles
		returnIdle = 8, homeThreshold = 6, checkTilt = true, fallBelow = 40,
	},
	{
		-- Tyres: rubber, so they bounce off a hit and keep rolling further than a barrel does.
		tag = "PropWheel",
		knockTag = "KnockWheel",
		physics = PhysicalProperties.new(0.5, 0.4, 0.5, 1, 1),
		returnIdle = 10, homeThreshold = 30, checkTilt = false, fallBelow = 60,
	},
	{
		-- Roadside signs: they knock over and fly like any other prop, and they are the one kind that
		-- costs the kart something -- under half top speed for well over two seconds, which is a place
		-- lost rather than a scratch, and still not the dead stop a boulder is.
		tag = "PropSign",
		knockTag = "KnockSign",
		physics = PhysicalProperties.new(1.6, 0.75, 0.05, 1, 1), -- heaviest prop: drops where it is hit
		returnIdle = 8, homeThreshold = 8, checkTilt = true, fallBelow = 40,
		drag = { factor = 0.45, seconds = 2.4 },
	},
	{
		-- Same as PropBarrel (shares KnockBarrel so the client kick rolls it identically) but it blows up.
		tag = "ExplosiveBarrel",
		knockTag = "KnockBarrel",
		physics = PhysicalProperties.new(0.6, 0.3, 0.25, 1, 1),
		returnIdle = 10, homeThreshold = 25, checkTilt = false, fallBelow = 60,
		explosive = true,
	},
}

-- Every Studio discovery tag, for the arena-prop stash (MapInstance): it has to find the authored
-- set inside a fresh clone before the clone is parented, and this table is where the set is defined.
function InteractiblePropService.tags(): { string }
	local out: { string } = {}
	for _, kind in KINDS do
		table.insert(out, kind.tag)
	end
	return out
end

type Prop = {
	part: BasePart,
	model: Model?,
	home: CFrame,
	kind: Kind,
	tagInst: Instance, -- the tagged Model/part the client watches DetonatedAt on
	layer: string, -- the match this prop belongs to ("" = training / lobby, one shared layer)
	fusing: boolean?, -- lit, rolling toward the blast
	exploding: boolean?, -- blown, hidden, waiting to respawn
}

local props: { Prop } = {}
local byPart: { [BasePart]: Prop } = {}
local byTag: { [Instance]: Prop } = {} -- what the untag/destroy signal hands back
local owner: { [BasePart]: Player } = {}
local lastPos: { [BasePart]: Vector3 } = {}
local idle: { [BasePart]: number } = {}
local lastSpeed: { [BasePart]: number } = {} -- explosive only: previous sample's horizontal speed
local explosiveCount = 0 -- >0 gates the detonation scan; a count, since arenas come and go
local dragCount = 0 -- ...and the same for the kinds that cost a kart speed on contact

local CLAIM_RANGE = 120
local HANDOFF_MARGIN = 30
local OWNERSHIP_INTERVAL = 0.2
local CHECK_INTERVAL = 0.5
local REST_MOVE = 2 -- studs/check under which the prop counts as "at rest"

local LOG = false
local function log(...)
	if LOG or workspace:GetAttribute("Kart_PropLog") == true then
		Log.print("[InteractibleProp]", ...)
	end
end

local function partCount(model: Model): number
	local n = 0
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			n += 1
		end
	end
	return n
end

local function largestPart(model: Model): BasePart?
	local best: BasePart? = nil
	local bestVol = -1
	for _, d in model:GetDescendants() do
		if d:IsA("BasePart") then
			local v = d.Size.X * d.Size.Y * d.Size.Z
			if v > bestVol then
				bestVol = v
				best = d
			end
		end
	end
	return best
end

-- Unanchor + weld a Model into one assembly (or prep a single part), drop every piece into the
-- kart-passthrough group, apply the kind's physics, and stamp the drive part with the runtime
-- knock tag the client kicks by. Server-owned to start; updateOwnership hands it to a driver.
local function makeKnockable(prop: Prop)
	local part = prop.part
	local function prep(p: BasePart)
		p.Anchored = false
		p.CanQuery = true
		if MatchLayer.isMatch(prop.layer) then
			KartCollisionGroups.setLayeredPassthrough(p)
		else
			KartCollisionGroups.setKartPassthrough(p)
		end
	end
	if prop.model then
		for _, d in prop.model:GetDescendants() do
			if d:IsA("BasePart") then
				prep(d)
				if d ~= part then
					d.Massless = true
					if not d:FindFirstChild("_knockWeld") then
						local w = Instance.new("WeldConstraint")
						w.Name = "_knockWeld"
						w.Part0 = part
						w.Part1 = d
						w.Parent = part
					end
				end
			end
		end
	else
		prep(part)
	end
	part.Massless = false
	part.CanCollide = true
	part.CustomPhysicalProperties = prop.kind.physics
	CollectionService:AddTag(part, prop.kind.knockTag)
	pcall(function()
		part:SetNetworkOwner(nil)
	end)
end

-- Which match a prop answers to. A race prop rides inside its match's own copy of the authored set,
-- which is stamped with the match id before it is parented (an exclusive arena stamps the whole
-- clone instead). Resolved ONCE at registration — a prop never changes arena.
--
-- The TRAINING set is stamped by nothing: it is authored straight into Workspace.Training and never
-- cloned. It still has to answer `training` rather than "", because kartsOnLayer matches a kart's
-- MatchId EXACTLY and a training kart carries MatchLayer.TRAINING. Answering "" asked for lobby
-- karts, of which there are none — no kart ever claimed a training prop, so nothing could kick one
-- and no barrel could ever be lit. Read off the folder name for the same reason `Arenas` is below:
-- there is no attribute on the authored area to read.
local function layerOf(inst: Instance): string
	local node: Instance? = inst
	local inArena, inTraining = false, false
	while node and node ~= workspace do
		local v = node:GetAttribute(MatchLayer.KART_ATTR)
		if typeof(v) == "string" and v ~= "" then
			return v
		end
		inArena = inArena or node.Name == "Arenas"
		inTraining = inTraining or node.Name == "Training"
		node = node.Parent
	end
	if inTraining then
		return MatchLayer.TRAINING
	end
	-- A prop sitting loose in a SHARED arena (no stamp anywhere above it) belongs to no match: it was
	-- tagged after the stash was taken, so no match ever got a copy of it. Answering "" would hand it
	-- to the lobby, half a world away. This id matches no scene, so it stays inert instead.
	return if inArena then "shared-arena" else ""
end

-- Which karts a prop answers to. Scoping matters for cost more than for distance (arena slots are
-- tens of thousands of studs apart, so a far match's kart could never be "near" a prop anyway):
-- unscoped, every prop in every live arena tested against every kart in the server, per tick.
--
-- A MATCH prop takes its own arena's folder. Anything else has no scene folder to read -- training
-- karts left the lobby's "" when training became its own layer -- so it walks every kart and matches
-- the layer id EXACTLY. Not isFreeRoam: that handed a training prop the lobby's karts as well, and
-- ownership could land on a driver 1900 studs away who will never kick it.
local function kartsOnLayer(layer: string): { Model }
	local out: { Model } = {}
	if MatchLayer.isMatch(layer) then
		local kf = MatchScene.kartsFolder(layer)
		if kf then
			for _, m in kf:GetChildren() do
				if m:IsA("Model") then
					table.insert(out, m)
				end
			end
		end
		return out
	end
	for _, m in MatchScene.eachKart() do
		if MatchLayer.kartLayer(m) == layer then
			table.insert(out, m)
		end
	end
	return out
end

-- The first race teaches three abilities and none of them is a barrel, so a tutorial layer's
-- explosives stay ordinary rolling props. Asked per tick, not at registration: the scene's Mode is
-- published by the phase, which an exclusive arena's props are already registered before.
local function explosivesHeld(layer: string): boolean
	if not MatchLayer.isMatch(layer) then
		return false
	end
	local scene = MatchScene.scene(layer)
	return scene ~= nil and scene:GetAttribute("Mode") == TutorialConfig.ModeId
end

-- Drop a prop out of every scan list. Called when its arena is torn down at the end of a round --
-- the props themselves die with the clone, but these tables are the service's own and would
-- otherwise grow by a whole map's worth of props (40-50) every single round, forever.
local function unregister(prop: Prop)
	local part = prop.part
	byPart[part] = nil
	byTag[prop.tagInst] = nil
	owner[part] = nil
	lastPos[part] = nil
	idle[part] = nil
	lastSpeed[part] = nil
	PhysicsGuard.unwatch(part)
	local at = table.find(props, prop)
	if at then
		table.remove(props, at)
	end
	if prop.kind.explosive then
		explosiveCount -= 1
	end
	if prop.kind.drag then
		dragCount -= 1
	end
end

-- Register a tagged instance (Model or part) as a prop. Idempotent per drive-part.
local function register(inst: Instance, kind: Kind)
	local part: BasePart?
	local model: Model? = nil
	if inst:IsA("Model") then
		part = inst.PrimaryPart or largestPart(inst)
		if part then
			inst.PrimaryPart = part
			model = inst
		end
	elseif inst:IsA("BasePart") then
		local m = inst:FindFirstAncestorWhichIsA("Model")
		if m and partCount(m) > 1 then
			m.PrimaryPart = inst
			model, part = m, inst
		else
			part = inst
		end
	end
	-- A tag signal can fire while the instance is still off the DataModel (a prop copy being built
	-- inside its container). Registering there would read the wrong layer -- the walk up finds no
	-- arena -- and unanchor it early. The caller parents it, and the parenting registers it.
	if not part or byPart[part] or not inst:IsDescendantOf(workspace) then
		return
	end
	local prop: Prop = {
		part = part,
		model = model,
		home = if model then model:GetPivot() else part.CFrame,
		kind = kind,
		tagInst = inst,
		layer = layerOf(inst),
	}
	byPart[part] = prop
	byTag[inst] = prop
	table.insert(props, prop)
	if kind.explosive then
		explosiveCount += 1
	end
	if kind.drag then
		dragCount += 1
	end
	makeKnockable(prop)
	log("registered", inst:GetFullName(), "as", kind.tag, "layer", if prop.layer == "" then "<free-roam>" else prop.layer)
end

local function kartPosByPlayer(layer: string): { [Player]: Vector3 }
	local out: { [Player]: Vector3 } = {}
	for _, model in kartsOnLayer(layer) do
		local uid = model:GetAttribute("OwnerUserId")
		local p = if typeof(uid) == "number" then Players:GetPlayerByUserId(uid) else nil
		if p then
			-- Live position: the physical Body is server-anchored, so GetPivot() is the stale spawn.
			out[p] = KartRegistry.positionByUserId(uid) or model:GetPivot().Position
		end
	end
	return out
end

local function setOwner(prop: Prop, newOwner: Player?)
	owner[prop.part] = newOwner
	if newOwner then
		-- Idempotent. From here the prop is client-simulated, which is also the only window in which
		-- it can be handed non-finite physics.
		PhysicsGuard.watch(prop.part, function()
			return owner[prop.part]
		end)
	end
	pcall(function()
		prop.part:SetNetworkOwner(newOwner) -- nil = server
	end)
	prop.part:SetAttribute(OWNER_ATTR, newOwner and newOwner.UserId or nil)
end

-- Hand each prop to the nearest driver in range, so that driver's client can kick it locally.
-- Hysteresis (HANDOFF_MARGIN) keeps it from flapping between two nearby karts.
local function updateOwnership()
	local byLayer: { [string]: { [Player]: Vector3 } } = {}
	for _, prop in props do
		if not prop.part.Parent or prop.exploding then
			continue
		end
		local kartPos = byLayer[prop.layer]
		if not kartPos then
			kartPos = kartPosByPlayer(prop.layer)
			byLayer[prop.layer] = kartPos
		end
		local pos = prop.part.Position
		local nearest: Player? = nil
		local nearestDist = math.huge
		for p, kp in kartPos do
			local d = (kp - pos).Magnitude
			if d < nearestDist then
				nearestDist = d
				nearest = p
			end
		end

		local current = owner[prop.part]
		if current and current.Parent ~= Players then
			current = nil
		end

		local newOwner = current
		if not current then
			if nearest and nearestDist <= CLAIM_RANGE then
				newOwner = nearest
			end
		elseif nearest and nearest ~= current and nearestDist <= CLAIM_RANGE then
			local curPos = kartPos[current]
			local curDist = if curPos then (curPos - pos).Magnitude else math.huge
			if curDist - nearestDist > HANDOFF_MARGIN then
				newOwner = nearest
			end
		end

		if newOwner ~= current then
			setOwner(prop, newOwner)
		end
	end
end

local function resetProp(prop: Prop)
	setOwner(prop, nil)
	prop.part.AssemblyLinearVelocity = Vector3.zero
	prop.part.AssemblyAngularVelocity = Vector3.zero
	if prop.model and prop.model.Parent then
		prop.model:PivotTo(prop.home)
	else
		prop.part:PivotTo(prop.home)
	end
	idle[prop.part] = 0
	lastPos[prop.part] = prop.home.Position
end

local function checkReturn(prop: Prop)
	local part = prop.part
	if not part.Parent or prop.fusing or prop.exploding then
		return
	end
	local kind = prop.kind
	local curCF = if prop.model then prop.model:GetPivot() else part.CFrame
	local pos = curCF.Position
	local home = prop.home.Position
	if pos.Y < home.Y - kind.fallBelow then
		resetProp(prop)
		return
	end
	local last = lastPos[part]
	local moved = if last then (pos - last).Magnitude else 0
	lastPos[part] = pos

	local displaced = (Vector3.new(pos.X, home.Y, pos.Z) - home).Magnitude > kind.homeThreshold
	local tipped = kind.checkTilt and curCF.UpVector.Y < 0.85
	if moved > REST_MOVE or not (displaced or tipped) then
		idle[part] = 0
		return
	end
	local t = (idle[part] or 0) + CHECK_INTERVAL
	idle[part] = t
	if t >= kind.returnIdle then
		resetProp(prop)
	end
end

type KartInfo = { model: Model, uid: number, pos: Vector3, speed: number, cf: CFrame, half: Vector3 }

local function kartsInfo(layer: string): { KartInfo }
	local out: { KartInfo } = {}
	for _, model in kartsOnLayer(layer) do
		local uid = model:GetAttribute("OwnerUserId")
		if typeof(uid) ~= "number" then
			continue
		end
		local pos = KartRegistry.positionByUserId(uid) or model:GetPivot().Position
		local speed = math.abs(KartRegistry.velocityByModel(model) or 0)
		-- Bodywork only: a kart wearing an ability prop (balloons, a shield shell) measures far
		-- wider than it can actually touch, and props were being knocked from studs away.
		local cf, half = Karts.chassisFootprint(model)
		table.insert(out, {
			model = model,
			uid = uid,
			pos = pos,
			speed = speed,
			cf = cf,
			half = half,
		})
	end
	return out
end

local function eachPart(prop: Prop, fn: (BasePart) -> ())
	if prop.model then
		for _, d in prop.model:GetDescendants() do
			if d:IsA("BasePart") then
				fn(d)
			end
		end
	else
		fn(prop.part)
	end
end

local function detonate(prop: Prop)
	if not prop.part.Parent then
		prop.fusing = false -- else the barrel is stuck lit and never checked again
		return
	end
	prop.fusing = false
	prop.exploding = true
	setOwner(prop, nil)
	local origin = prop.part.Position

	for _, k in kartsInfo(prop.layer) do
		if (k.pos - origin).Magnitude > BLAST_RADIUS then
			continue
		end
		local away = Vector3.new(k.pos.X - origin.X, 0, k.pos.Z - origin.Z)
		if away.Magnitude < 1e-3 then
			away = Vector3.xAxis
		end
		-- Before the fling, so the HitAt it stamps also keeps the flung stop from reading as a wall crash.
		local edge = math.clamp((k.pos - origin).Magnitude / BLAST_RADIUS, 0, 1)
		KartDamage.hit(k.model, KartHealthConfig.BarrelDamage * (1 - (1 - KartHealthConfig.BarrelEdgeShare) * edge), away.Unit)
		Effects.fling(k.model, away, FLING_OUT, FLING_UP)
		Effects.tumble(k.model, TUMBLE_RATE, TUMBLE_SECONDS)
		Effects.stun(k.model, STUN_SECONDS)
	end

	-- Fresh synced-clock timestamp = the client boom trigger (ExplosiveBarrelController).
	prop.tagInst:SetAttribute("DetonatedAt", workspace:GetServerTimeNow())

	prop.part.AssemblyLinearVelocity = Vector3.zero
	prop.part.AssemblyAngularVelocity = Vector3.zero
	prop.part.Anchored = true
	local saved: { { any } } = {}
	eachPart(prop, function(p)
		table.insert(saved, { p, p.Transparency, p.CanCollide, p.CanTouch, p.CanQuery })
		p.Transparency = 1
		p.CanCollide = false
		p.CanTouch = false
		p.CanQuery = false
	end)

	task.delay(BOOM_RESPAWN, function()
		if not prop.part.Parent then
			return
		end
		for _, s in saved do
			local p = s[1] :: BasePart
			if p.Parent then
				p.Transparency = s[2]
				p.CanCollide = s[3]
				p.CanTouch = s[4]
				p.CanQuery = s[5]
			end
		end
		prop.part.Anchored = false
		resetProp(prop) -- back home, ownership cleared, ready to knock again
		prop.exploding = false
	end)
end

local function fuse(prop: Prop)
	prop.fusing = true
	task.delay(FUSE_SECONDS, function()
		detonate(prop)
	end)
end

-- Where along the kart's travel SEGMENT it passed closest to the barrel, rather than where it
-- happened to be at sample time: this runs at DETONATE_INTERVAL and a kart covers >10 studs between
-- samples. The footprint is carried to that point so the test is against the bodywork that swept
-- past, not against a circle round the sample.
local function sweptClosest(a: Vector3, b: Vector3, p: Vector3): Vector3
	local dx, dz = b.X - a.X, b.Z - a.Z
	local len2 = dx * dx + dz * dz
	local t = 0
	if len2 > 1e-6 and len2 <= MAX_SWEEP * MAX_SWEEP then
		t = math.clamp(((p.X - a.X) * dx + (p.Z - a.Z) * dz) / len2, 0, 1)
	elseif len2 > 1e-6 then
		t = 1
	end
	return a:Lerp(b, t)
end

-- Explosive-only: light the fuse the moment a kart touches it; the client kick keeps it rolling until
-- the blast. Contact alone — it used to want a hard hit (55 studs/sec) or a second of leaning on it,
-- so nudging one at parking speed did nothing and the barrel read as inert.
local function checkDetonate(prop: Prop, karts: { KartInfo }, prev: { [number]: Vector3 })
	local origin = prop.part.Position
	local radius = math.max(prop.part.Size.X, prop.part.Size.Z) / 2

	-- A whack shows up as a velocity spike on the barrel itself. That is the reliable signal: the
	-- client kick (BounceBallController) launches a barrel at 32+ studs/sec on the first frame of
	-- contact, so it is out of the proximity window below before the next sample even runs — hits
	-- were being missed at random depending on where the 10Hz tick landed.
	local v = prop.part.AssemblyLinearVelocity
	local hspeed = Vector3.new(v.X, 0, v.Z).Magnitude
	local rise = hspeed - (lastSpeed[prop.part] or 0)
	lastSpeed[prop.part] = hspeed
	if hspeed >= KICK_SPEED and rise >= KICK_RISE then
		for _, k in karts do
			if (Vector3.new(k.pos.X, origin.Y, k.pos.Z) - origin).Magnitude <= KICK_RANGE then
				fuse(prop)
				return
			end
		end
	end

	for _, k in karts do
		local at = sweptClosest(prev[k.uid] or k.pos, k.pos, origin)
		local gap = Karts.flatGap(k.cf + (at - k.pos), k.half, origin)
		local vert = math.abs(k.pos.Y - origin.Y)
		if gap <= radius + CONTACT_PAD and vert <= prop.part.Size.Y / 2 + VERT_PAD then
			fuse(prop)
			return
		end
	end
end

-- A bump costs speed, it does not stop the kart: the prop is in the kart-passthrough group, so the
-- sim never sees a wall here and the cost has to be applied to the kart itself. Same swept contact
-- test as the barrel, because a sign is just as easy to drive past between two 10Hz samples.
local function checkDrag(prop: Prop, karts: { KartInfo }, prev: { [number]: Vector3 })
	local cost = prop.kind.drag
	if not cost then
		return
	end
	local origin = prop.part.Position
	local radius = math.max(prop.part.Size.X, prop.part.Size.Z) / 2
	for _, k in karts do
		local at = sweptClosest(prev[k.uid] or k.pos, k.pos, origin)
		local gap = Karts.flatGap(k.cf + (at - k.pos), k.half, origin)
		local vert = math.abs(k.pos.Y - origin.Y)
		if gap <= radius + CONTACT_PAD and vert <= prop.part.Size.Y / 2 + VERT_PAD then
			Effects.slow(k.model, cost.factor, cost.seconds)
		end
	end
end

-- Register everything tagged under `root`, for content that is BUILT and then parented in one go
-- (a match's copy of an arena's props): whether the tag signal fires on the clone or on the parenting
-- is not something a caller should have to know. Idempotent -- a prop already registered is skipped.
function InteractiblePropService.scan(root: Instance)
	for _, kind in KINDS do
		for _, inst in root:GetDescendants() do
			if CollectionService:HasTag(inst, kind.tag) then
				register(inst, kind)
			end
		end
		if CollectionService:HasTag(root, kind.tag) then
			register(root, kind)
		end
	end
end

function InteractiblePropService:Init()
	for _, kind in KINDS do
		for _, inst in CollectionService:GetTagged(kind.tag) do
			register(inst, kind)
		end
	end
end

function InteractiblePropService:Start()
	-- A round's arena is cloned in mid-session, so the added signal is not just for hand-tagging in
	-- Studio: it is how every race map's props are discovered at all. The removed signal is the other
	-- half — it fires for tagged descendants when the arena is destroyed at teardown.
	for _, kind in KINDS do
		CollectionService:GetInstanceAddedSignal(kind.tag):Connect(function(inst)
			register(inst, kind)
		end)
		CollectionService:GetInstanceRemovedSignal(kind.tag):Connect(function(inst)
			local prop = byTag[inst]
			if prop then
				unregister(prop)
			end
		end)
	end

	local prevKartPos: { [number]: Vector3 } = {}
	local sinceOwner, sinceCheck, sinceBoom = 0, 0, 0
	RunService.Heartbeat:Connect(function(dt)
		sinceOwner += dt
		if sinceOwner >= OWNERSHIP_INTERVAL then
			sinceOwner = 0
			updateOwnership()
		end
		sinceCheck += dt
		if sinceCheck >= CHECK_INTERVAL then
			sinceCheck = 0
			-- Reverse, because a prop whose arena was torn down leaves the list here. The removal
			-- signal below normally gets there first; this is the backstop that guarantees no round's
			-- props outlive their round, whatever order the engine tears a clone down in.
			for i = #props, 1, -1 do
				local prop = props[i]
				if not prop.part:IsDescendantOf(workspace) then
					unregister(prop)
				else
					checkReturn(prop)
				end
			end
		end
		sinceBoom += dt
		if sinceBoom >= DETONATE_INTERVAL and explosiveCount + dragCount > 0 then
			sinceBoom = 0
			local byLayer: { [string]: { KartInfo } } = {}
			local heldByLayer: { [string]: boolean } = {}
			local function kartsFor(prop: Prop): { KartInfo }
				local karts = byLayer[prop.layer]
				if not karts then
					karts = kartsInfo(prop.layer)
					byLayer[prop.layer] = karts
				end
				return karts
			end
			local function heldFor(prop: Prop): boolean
				local held = heldByLayer[prop.layer]
				if held == nil then
					held = explosivesHeld(prop.layer)
					heldByLayer[prop.layer] = held
				end
				return held
			end
			for _, prop in props do
				if not prop.part.Parent then
					continue
				end
				if prop.kind.explosive and not prop.fusing and not prop.exploding and not heldFor(prop) then
					checkDetonate(prop, kartsFor(prop), prevKartPos)
				elseif prop.kind.drag then
					checkDrag(prop, kartsFor(prop), prevKartPos)
				end
			end
			table.clear(prevKartPos)
			for _, karts in byLayer do
				for _, k in karts do
					prevKartPos[k.uid] = k.pos
				end
			end
		end
	end)
end

return InteractiblePropService
