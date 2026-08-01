--@title: InteractiblePropService
--[[@description:
	Training "Interactible" knock-props (Box / Barrel / Cone / Wheel) — a separate system from the
	BounceBall balls. Discovered purely by TAG applied in Studio (PropBox / PropBarrel /
	PropCone / PropWheel) so you pick exactly which props are live; tag the Model (welded into one
	rigid assembly) or a single part.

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
local MatchScene = require(game:GetService("ReplicatedStorage").Scripts.MatchScene)
local Effects = require(game:GetService("ReplicatedStorage").Scripts.Abilities.Util.Effects)

local InteractiblePropService = {}

local OWNER_ATTR = "KnockOwner"

-- Explosive-barrel detonation (the ExplosiveBarrel kind only). A kart in contact AT SPEED (or
-- lingering) starts a fuse; it keeps rolling from the client kick, then blows: AoE fling/tumble/stun
-- + a DetonatedAt stamp the client (ExplosiveBarrelController) plays the boom off, then it respawns.
local BLAST_RADIUS = 34
local FLING_OUT = 48
local FLING_UP = 58
local TUMBLE_RATE = math.rad(540)
local TUMBLE_SECONDS = 1.5
local STUN_SECONDS = 0.6
local SPEED_THRESHOLD = 55
local DWELL_SECONDS = 1.0
local CONTACT_PAD = 3
local VERT_PAD = 6
local FUSE_SECONDS = 0.8
local BOOM_RESPAWN = 8
local DETONATE_INTERVAL = 0.1

type Kind = {
	tag: string, -- Studio discovery tag
	knockTag: string, -- runtime tag stamped on the drive part; the client kicks by this
	physics: PhysicalProperties,
	returnIdle: number, -- seconds at rest + displaced before it returns home
	homeThreshold: number, -- studs from home (XZ) past which it counts as displaced
	checkTilt: boolean, -- also return it if knocked over
	fallBelow: number, -- studs below home Y ⇒ fell out of the world
	explosive: boolean?, -- detonates on a hard hit instead of just rolling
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
		-- Same as PropBarrel (shares KnockBarrel so the client kick rolls it identically) but it blows up.
		tag = "ExplosiveBarrel",
		knockTag = "KnockBarrel",
		physics = PhysicalProperties.new(0.6, 0.3, 0.25, 1, 1),
		returnIdle = 10, homeThreshold = 25, checkTilt = false, fallBelow = 60,
		explosive = true,
	},
}

type Prop = {
	part: BasePart,
	model: Model?,
	home: CFrame,
	kind: Kind,
	tagInst: Instance, -- the tagged Model/part the client watches DetonatedAt on
	dwell: { [number]: number }, -- per-kart userId → seconds of contact (explosive only)
	fusing: boolean?, -- lit, rolling toward the blast
	exploding: boolean?, -- blown, hidden, waiting to respawn
}

local props: { Prop } = {}
local byPart: { [BasePart]: Prop } = {}
local owner: { [BasePart]: Player } = {}
local lastPos: { [BasePart]: Vector3 } = {}
local idle: { [BasePart]: number } = {}

local CLAIM_RANGE = 120
local HANDOFF_MARGIN = 30
local OWNERSHIP_INTERVAL = 0.2
local CHECK_INTERVAL = 0.5
local REST_MOVE = 2 -- studs/check under which the prop counts as "at rest"

local LOG = false
local function log(...)
	if LOG or workspace:GetAttribute("Kart_PropLog") == true then
		print("[InteractibleProp]", ...)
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
		KartCollisionGroups.setKartPassthrough(p)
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
	if not part or byPart[part] then
		return
	end
	local prop: Prop = {
		part = part,
		model = model,
		home = if model then model:GetPivot() else part.CFrame,
		kind = kind,
		tagInst = inst,
		dwell = {},
	}
	byPart[part] = prop
	table.insert(props, prop)
	makeKnockable(prop)
	log("registered", inst:GetFullName(), "as", kind.tag)
end

local function kartPosByPlayer(): { [Player]: Vector3 }
	local out: { [Player]: Vector3 } = {}
	for _, model in MatchScene.eachKart() do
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
	pcall(function()
		prop.part:SetNetworkOwner(newOwner) -- nil = server
	end)
	prop.part:SetAttribute(OWNER_ATTR, newOwner and newOwner.UserId or nil)
end

-- Hand each prop to the nearest driver in range, so that driver's client can kick it locally.
-- Hysteresis (HANDOFF_MARGIN) keeps it from flapping between two nearby karts.
local function updateOwnership()
	local kartPos = kartPosByPlayer()
	for _, prop in props do
		if not prop.part.Parent or prop.exploding then
			continue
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

type KartInfo = { model: Model, uid: number, pos: Vector3, speed: number, reach: number }

local function kartsInfo(): { KartInfo }
	local out: { KartInfo } = {}
	for _, model in MatchScene.eachKart() do
		local uid = model:GetAttribute("OwnerUserId")
		if typeof(uid) ~= "number" then
			continue
		end
		local pos = KartRegistry.positionByUserId(uid) or model:GetPivot().Position
		local speed = math.abs(KartRegistry.velocityByModel(model) or 0)
		local extents = model:GetExtentsSize()
		table.insert(out, {
			model = model,
			uid = uid,
			pos = pos,
			speed = speed,
			reach = math.max(extents.X, extents.Z) / 2,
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
		return
	end
	prop.fusing = false
	prop.exploding = true
	setOwner(prop, nil)
	local origin = prop.part.Position

	for _, k in kartsInfo() do
		if (k.pos - origin).Magnitude > BLAST_RADIUS then
			continue
		end
		local away = Vector3.new(k.pos.X - origin.X, 0, k.pos.Z - origin.Z)
		if away.Magnitude < 1e-3 then
			away = Vector3.xAxis
		end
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

-- Explosive-only: light the fuse on a hard hit; the client kick keeps it rolling until the blast.
local function checkDetonate(prop: Prop, karts: { KartInfo }, dt: number)
	local origin = prop.part.Position
	local radius = math.max(prop.part.Size.X, prop.part.Size.Z) / 2
	for _, k in karts do
		local flat = (Vector3.new(k.pos.X, origin.Y, k.pos.Z) - origin).Magnitude
		local vert = math.abs(k.pos.Y - origin.Y)
		if flat <= radius + k.reach + CONTACT_PAD and vert <= radius + VERT_PAD then
			local hit = k.speed >= SPEED_THRESHOLD
			if not hit then
				prop.dwell[k.uid] = (prop.dwell[k.uid] or 0) + dt
				hit = prop.dwell[k.uid] >= DWELL_SECONDS
			end
			if hit then
				prop.fusing = true
				table.clear(prop.dwell)
				task.delay(FUSE_SECONDS, function()
					detonate(prop)
				end)
				return
			end
		else
			prop.dwell[k.uid] = nil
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
	-- Runtime tagging (tag a prop while the game runs / streams in later): set it up on the fly.
	for _, kind in KINDS do
		CollectionService:GetInstanceAddedSignal(kind.tag):Connect(function(inst)
			register(inst, kind)
		end)
	end

	if #props == 0 then
		warn("[InteractibleProp] no tagged props found — tag Models/parts with PropBox / PropBarrel / PropCone / PropWheel / ExplosiveBarrel")
	end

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
			for _, prop in props do
				checkReturn(prop)
			end
		end
		sinceBoom += dt
		if sinceBoom >= DETONATE_INTERVAL then
			local elapsed = sinceBoom
			sinceBoom = 0
			local karts: { KartInfo }? = nil
			for _, prop in props do
				if prop.kind.explosive and not prop.fusing and not prop.exploding and prop.part.Parent then
					karts = karts or kartsInfo()
					checkDetonate(prop, karts, elapsed)
				end
			end
		end
	end)
end

return InteractiblePropService
