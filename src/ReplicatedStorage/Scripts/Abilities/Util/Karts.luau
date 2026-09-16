--!strict
--@title: Abilities.Util.Karts
-- Shared kart lookups. Karts are Models (OwnerUserId attribute + child BasePart "Body") living in
-- their match's scene (MatchScene: workspace.Matches.<id>.Karts). Always go through MatchScene, never
-- a hardcoded folder. Returns nil/empty rather than asserting — scenes are briefly empty mid-respawn.

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)

local KART_PROBE_TAG = "KartProbe"

local Karts = {}

export type KartRef = {
	kart: Model,
	body: BasePart,
	-- Authoritative world position (server: sim state; client: live rendered Body). Prefer this
	-- over `body.Position` -- the server no longer moves the physical Body, so its CFrame is stale
	-- server-side. See Karts.getPos / setPositionProvider.
	pos: Vector3,
	ownerId: number,
}

-- The server stops moving the physical kart Body (it auto-replicated to every client and was pure
-- waste -- clients render from the pose stream). But server-side ability targeting/AoE/LoS read kart
-- position, so KartService injects a provider here that returns the authoritative sim pose. This
-- module is shared: on the client (or before injection) provider is nil and we read the live Body,
-- which the render layer keeps current.
local positionProvider: ((Model) -> (Vector3?, CFrame?, number?))? = nil

function Karts.setPositionProvider(fn: ((Model) -> (Vector3?, CFrame?, number?))?)
	positionProvider = fn
end

-- REWIND. The caster aimed at their SCREEN, which draws opponents a render delay in the past; their
-- cast then costs an upstream trip on top. Resolving it against the server's latest pose is
-- therefore resolving it against a world the caster never saw -- at racing speed, tens of studs off,
-- wider than any hit radius. Inside Karts.withRewind, every position/CFrame read below answers as of
-- the given instant instead, so a cast lands where the caster was actually pointing.
--
-- Server-only: KartService injects a provider backed by its own recorded pose history. On the client
-- this stays nil and reads fall through to the live render, which is already the right instant.
local rewindProvider: ((Model, number) -> (Vector3?, CFrame?))? = nil
local rewindAt: number? = nil

function Karts.setRewindProvider(fn: ((Model, number) -> (Vector3?, CFrame?))?)
	rewindProvider = fn
end

-- Resolve every kart read inside `fn` as of server time `t`. Nested calls and errors both restore
-- the previous instant -- leaking a rewind would silently backdate unrelated targeting. A non-positive
-- or absent `t` (a force-cast, a bot, a client that sent none) runs `fn` untouched, on live positions.
function Karts.withRewind(t: number?, fn: (...any) -> ...any): ...any
	if not t or t <= 0 or not rewindProvider then
		return fn()
	end
	local previous = rewindAt
	rewindAt = t
	local returned = table.pack(pcall(fn))
	rewindAt = previous
	if not returned[1] then
		error(returned[2], 0)
	end
	return table.unpack(returned, 2, returned.n)
end

function Karts.findByOwner(ownerId: number): Model?
	return MatchScene.findByOwner(ownerId)
end

-- Approx Body-center → kart roof + a small margin, so the clamp keeps the roof under the ceiling.
local LIFT_ROOF_CLEARANCE = 1.8

-- Studs to lift a kart on an ability launch (Jump / Balloon), capped so its roof does NOT
-- teleport THROUGH a low ceiling / overhang (the instant `state.position += up` bypasses the
-- collision sweep). Own-kart only: driver-`apply` runs on the caster's client, where LocalPlayer's
-- kart resolves; a clientless bot (LocalPlayer nil) or an unresolved kart just gets the full lift.
-- If the clamped lift ends up below the airborne threshold, the launch simply fizzles under the
-- ceiling instead of clipping through it.
function Karts.ceilingClampedLift(origin: Vector3, maxLift: number): number
	local lp = Players.LocalPlayer
	if not lp then
		return maxLift
	end
	local kart = Karts.findByOwner(lp.UserId)
	if not kart then
		return maxLift
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.IgnoreWater = true
	local exclude: { Instance } = { kart }
	if lp.Character then
		table.insert(exclude, lp.Character)
	end
	params.FilterDescendantsInstances = exclude
	local hit = workspace:Raycast(origin, Vector3.new(0, maxLift + LIFT_ROOF_CLEARANCE, 0), params)
	if not hit then
		return maxLift
	end
	return math.clamp((hit.Position.Y - origin.Y) - LIFT_ROOF_CLEARANCE, 0, maxLift)
end

function Karts.getBody(kartModel: Model?): BasePart?
	-- Central cached lookup (MatchScene indexes Body per scene kart); untracked models
	-- fall through to a direct FindFirstChild inside bodyOf.
	return MatchScene.bodyOf(kartModel)
end

-- The kart's own bodywork, in the Body's frame. Everything an ability parents INTO a kart -- the
-- shield shell, a balloon bunch over the roof, a magnet prop -- is tagged KartProbe, so skipping that
-- tag leaves the chassis. Model:GetBoundingBox() counts all of it, and every fit measured off the raw
-- box therefore grew with whatever happened to be up: the shield sized itself to swallow the balloons,
-- and the shell in turn doubled the reach that kart-extent reads hand to training props.
--
-- The tag is opt-in and callers forget it, so structure backstops it: a kart is loose parts plus
-- colour/effect FOLDERS and never nests a Model (true of all 23 templates), which makes any Model
-- inside one somebody's prop -- a garage showpiece, a gunner rig, a decoy twin. Untagged, those
-- lifted the shield dome 1.4-3.5 studs off the chassis it is supposed to be centred on.
local function isChassisPart(kart: Model, part: BasePart): boolean
	if CollectionService:HasTag(part, KART_PROBE_TAG) then
		return false
	end
	-- A part that cannot collide, be touched OR be queried is not something the kart can touch
	-- anything WITH: it is a VFX carrier (every effect scrubs all three on the way in -- nitro
	-- plumes weld theirs straight onto the Body, where the Model rule below never sees them).
	-- Every kart template's bodywork sets all three; the one part that doesn't is the Seat, which
	-- sits inside the box anyway.
	if not part.CanCollide and not part.CanTouch and not part.CanQuery then
		return false
	end
	local node: Instance? = part.Parent
	while node and node ~= kart do
		if node:IsA("Model") or (node:IsA("Folder") and node.Name:sub(-9) == "Showpiece") then
			return false
		end
		node = node.Parent
	end
	return true
end

function Karts.chassisBounds(kart: Model): (CFrame, Vector3)
	local body = Karts.getBody(kart)
	local base = if body then body.CFrame else kart:GetPivot()
	local inv = base:Inverse()
	local lo: Vector3?, hi: Vector3? = nil, nil
	for _, d in kart:GetDescendants() do
		if not d:IsA("BasePart") or not isChassisPart(kart, d) then
			continue
		end
		local cf = inv * d.CFrame
		local h = d.Size * 0.5
		local r, u, l = cf.RightVector, cf.UpVector, cf.LookVector
		local ext = Vector3.new(
			math.abs(r.X) * h.X + math.abs(u.X) * h.Y + math.abs(l.X) * h.Z,
			math.abs(r.Y) * h.X + math.abs(u.Y) * h.Y + math.abs(l.Y) * h.Z,
			math.abs(r.Z) * h.X + math.abs(u.Z) * h.Y + math.abs(l.Z) * h.Z
		)
		local pLo, pHi = cf.Position - ext, cf.Position + ext
		lo = if lo then lo:Min(pLo) else pLo
		hi = if hi then hi:Max(pHi) else pHi
	end
	if not lo or not hi then
		return kart:GetBoundingBox()
	end
	return base * CFrame.new((lo + hi) * 0.5), hi - lo
end

-- The bodywork's flat FOOTPRINT -- its box and half extents -- for "can the kart touch this" tests.
-- A kart is twice as long as it is wide, so the single radius these used to take (max(length, width)
-- / 2, a circle drawn round the longest axis) reached a whole kart length out to the SIDE, where the
-- bodywork stops half that far: props were knocked over by a kart that drove past them.
function Karts.chassisFootprint(kart: Model): (CFrame, Vector3)
	local cf, size = Karts.chassisBounds(kart)
	return cf, size * 0.5
end

-- Flat (XZ) gap from `point` to that box: 0 anywhere inside it, else the distance to its nearest
-- face or corner. Cheap enough per prop; the box itself is what costs, so callers cache it.
function Karts.flatGap(cf: CFrame, half: Vector3, point: Vector3): number
	local p = cf:PointToObjectSpace(point)
	local dx = math.max(math.abs(p.X) - half.X, 0)
	local dz = math.max(math.abs(p.Z) - half.Z, 0)
	return math.sqrt(dx * dx + dz * dz)
end

-- Authoritative world position of a kart. Server: injected provider reads the sim state; client / no
-- provider: the live rendered Body. Returns nil only if the kart is gone.
function Karts.getPos(kart: Model?): Vector3?
	if not kart then return nil end
	if rewindAt and rewindProvider then
		local p = rewindProvider(kart, rewindAt)
		if p then return p end
	end
	if positionProvider then
		local p = positionProvider(kart)
		if p then return p end
	end
	local body = MatchScene.bodyOf(kart)
	return if body then body.Position else nil
end

-- As getPos but the full transform (yaw-only server-side, matching how the Body was written). Used
-- for facing (RightVector/LookVector) and mount offsets.
function Karts.getCFrame(kart: Model?): CFrame?
	if not kart then return nil end
	if rewindAt and rewindProvider then
		local _, c = rewindProvider(kart, rewindAt)
		if c then return c end
	end
	if positionProvider then
		local _, c = positionProvider(kart)
		if c then return c end
	end
	local body = MatchScene.bodyOf(kart)
	return if body then body.CFrame else nil
end

-- Forward speed (studs/sec, signed). Server: from sim state via the provider. Client / no provider:
-- the kart's Speed attribute -- set LOCALLY (non-replicating) by Own/RemoteKartView, since the server
-- no longer replicates Speed (it churned globally+reliably every tick, the recv hog). 0 if unknown.
function Karts.getSpeed(kart: Model?): number
	if not kart then return 0 end
	if positionProvider then
		local _, _, v = positionProvider(kart)
		if v ~= nil then return v end
	end
	local attr = kart:GetAttribute("Speed")
	return if typeof(attr) == "number" then attr else 0
end

-- AIR DODGE. Ground-level attacks (the black hole throat, a rocket blast, a thrown gob) test flat
-- XZ distance, which grips a kart that has jumped clean over them. A kart this far above the
-- attack's own plane has cleared it: the ability jump tops out ~17 studs and a balloon float ~42,
-- so both counter, while a curb or a ramp crest does not.
Karts.AIR_DODGE_STUDS = 10

-- Height above the road, for the callers with no natural plane to measure against (see
-- Runtime's `airDodge`). Measured from the sim position, i.e. the body centre, so a grounded kart
-- reads its ride height rather than 0. Cached because the callers are per-tick effect applies.
local AIR_PROBE_STUDS = 300
local AIR_CACHE_SEC = 0.1
local roadCache: { [Model]: { at: number, y: number? } } = setmetatable({}, { __mode = "k" }) :: any

-- Y of the road under `kart`, nil over a void. The whole match scene is excluded so other karts
-- and their VFX never read as ground.
function Karts.roadY(kart: Model?): number?
	if not kart then return nil end
	local cached = roadCache[kart]
	local t = os.clock()
	if cached and t - cached.at < AIR_CACHE_SEC then return cached.y end
	local pos = Karts.getPos(kart)
	if not pos then return nil end
	local rcp = RaycastParams.new()
	rcp.FilterType = Enum.RaycastFilterType.Exclude
	rcp.IgnoreWater = true
	local sceneRoot = workspace:FindFirstChild(MatchScene.MATCHES_ROOT)
	rcp.FilterDescendantsInstances = if sceneRoot then { sceneRoot } else {}
	local hit = workspace:Raycast(pos, Vector3.new(0, -AIR_PROBE_STUDS, 0), rcp)
	local y = if hit then hit.Position.Y else nil
	roadCache[kart] = { at = t, y = y }
	return y
end

function Karts.airHeight(kart: Model?): number
	local y = Karts.roadY(kart)
	if not y then return 0 end
	local pos = Karts.getPos(kart)
	return if pos then pos.Y - y else 0
end

-- Resolve (kart, body) for OnActivated. Prefers dispatcher-supplied kartModel, falls
-- back to owner lookup. (nil, nil) if either is missing.
function Karts.onActivatedSetup(ownerId: number, kartModel: Model?): (Model?, BasePart?)
	local kart = kartModel or Karts.findByOwner(ownerId)
	local body = Karts.getBody(kart)
	if not kart or not body then return nil, nil end
	return kart, body
end

function Karts.isLocalActivator(ownerId: number): boolean
	local lp = Players.LocalPlayer
	return lp ~= nil and lp.UserId == ownerId
end

function Karts.getRiderCharacter(ownerId: number): Model?
	local p = Players:GetPlayerByUserId(ownerId)
	return if p then p.Character else nil
end

-- Equipped skin id from the `Skin_<abilityId>` attribute. nil = use default look.
function Karts.getSkin(kart: Model?, abilityId: string): string?
	if not kart then return nil end
	local v = kart:GetAttribute("Skin_" .. abilityId)
	return if typeof(v) == "string" and #v > 0 then v else nil
end

-- Per-kart mount Attachment for welding props. Lookup order: `AbilityMount_<id>`,
-- `<id>Mount`, then generic `FrontMount`/`BackMount`. Its WorldCFrame is the spawn pose,
-- so artists set facing in Studio without code changes.
export type MountDirection = "front" | "back"

function Karts.getMount(kart: Model?, abilityId: string, direction: MountDirection?): Attachment?
	if not kart then return nil end
	local genericMount = if direction == "back" then "BackMount" else "FrontMount"
	local names = {
		"AbilityMount_" .. abilityId,
		abilityId .. "Mount",
		genericMount,
		-- Common misnamings, accepted so a typo'd attachment still works.
		(if direction == "back" then "Back" else "Front"),
		(if direction == "back" then "BackAttachment" else "FrontAttachment"),
	}
	for _, n in names do
		local found = kart:FindFirstChild(n, true)
		if found and found:IsA("Attachment") then return found end
	end
	-- The body-local offset below is a supported placement, not a failure, so this is opt-in:
	-- workspace:SetAttribute("Kart_MountWarn", true) when auditing mounts (docs/kart-mount-audit.md).
	-- One-shot warn per kart (flag stamped as an attribute) so it doesn't spam.
	local warnFlag = "MountWarned_" .. abilityId .. "_" .. (direction or "front")
	if workspace:GetAttribute("Kart_MountWarn") == true and not kart:GetAttribute(warnFlag) then
		kart:SetAttribute(warnFlag, true)
		warn(string.format(
			"[Karts.getMount] no %s mount found on kart %q for ability %q — tried: %s. Falling back to body-local offset.",
			direction or "front",
			kart.Name,
			abilityId,
			table.concat(names, ", ")
		))
	end
	return nil
end

-- "FFA" or missing TeamId = no team; two karts sharing a non-FFA TeamId are allies.
local FFA = "FFA"

function Karts.getTeam(kart: Model?): string?
	if not kart then return nil end
	local v = kart:GetAttribute("TeamId")
	return if typeof(v) == "string" and #v > 0 then v else FFA
end

function Karts.areAllies(a: Model?, b: Model?): boolean
	if not a or not b or a == b then return false end
	local ta, tb = Karts.getTeam(a), Karts.getTeam(b)
	if not ta or not tb or ta == FFA or tb == FFA then return false end
	return ta == tb
end

-- Friendly fire is OFF everywhere: a caster's teammate is never a valid victim. Inert in FFA,
-- where areAllies is always false.
function Karts.isFriendly(casterOwnerId: number, victimKart: Model?): boolean
	return Karts.areAllies(Karts.findByOwner(casterOwnerId), victimKart)
end

-- Team ids reach the client as "Red"/"Blue" or as "T<n>" (RoundService.teamTag); "FFA" and
-- anything unrecognised use gray.
local NEUTRAL_COLOR = Color3.fromRGB(180, 180, 180)
local TEAM_PALETTE: { Color3 } = {
	Color3.fromRGB(235, 70, 70),
	Color3.fromRGB(80, 150, 240),
	Color3.fromRGB(90, 210, 120),
	Color3.fromRGB(245, 180, 60),
	Color3.fromRGB(180, 120, 240),
	Color3.fromRGB(80, 220, 220),
}
local TEAM_COLORS: { [string]: Color3 } = {
	Red = TEAM_PALETTE[1],
	Blue = TEAM_PALETTE[2],
}

local function teamIndex(teamId: string): number?
	local n = teamId:match("^T(%d+)$")
	return if n then tonumber(n) else nil
end

function Karts.teamColor(teamId: string?): Color3
	if not teamId then return NEUTRAL_COLOR end
	local named = TEAM_COLORS[teamId]
	if named then return named end
	local idx = teamIndex(teamId)
	if not idx then return NEUTRAL_COLOR end
	return TEAM_PALETTE[idx % #TEAM_PALETTE + 1]
end

function Karts.teamLabel(teamId: string?): string
	if not teamId then return FFA end
	local idx = teamIndex(teamId)
	return if idx then "TEAM " .. tostring(idx + 1) else teamId:upper()
end

-- World CFrame to spawn a prop at: the mount Attachment if present, else body-local.
function Karts.mountCFrame(
	kart: Model?,
	abilityId: string,
	direction: MountDirection?,
	fallbackLocal: CFrame?
): CFrame?
	local mount = Karts.getMount(kart, abilityId, direction)
	if mount then return mount.WorldCFrame end
	local cf = Karts.getCFrame(kart)
	if not cf then return nil end
	local default = if direction == "back"
		then CFrame.new(0, 0.5, 4)
		else CFrame.new(0, 1.5, -4)
	return cf * (fallbackLocal or default)
end

-- Bots own negative synthetic ids (docs/bots.md). No client applies a hit to one, so the server has to.
function Karts.isBot(ownerId: number): boolean
	return ownerId < 0
end

-- Player whose UserId matches the kart's OwnerUserId. Nil if they've left.
function Karts.getOwnerPlayer(kart: Model?): Player?
	if not kart then return nil end
	local oid = kart:GetAttribute("OwnerUserId")
	if typeof(oid) ~= "number" then return nil end
	return Players:GetPlayerByUserId(oid :: number)
end

-- Active effect kinds: `Effect_<Kind>_Until` attributes (GetServerTimeNow deadline) not
-- yet expired, sorted for determinism.
export type EffectName = string

function Karts.getActiveEffects(kart: Model?): { EffectName }
	local out: { EffectName } = {}
	if not kart then return out end
	-- Synced server clock to match the stamps (stamper/reader are different machines).
	local now = workspace:GetServerTimeNow()
	for name, value in kart:GetAttributes() do
		if typeof(value) == "number" then
			local kind = string.match(name, "^Effect_(.+)_Until$")
			if kind and now <= value then
				table.insert(out, kind)
			end
		end
	end
	table.sort(out)
	return out
end

-- Flat (XZ) distance between two karts' Body parts. math.huge if either is missing.
function Karts.distance(a: Model?, b: Model?): number
	local pa, pb = Karts.getPos(a), Karts.getPos(b)
	if not pa or not pb then return math.huge end
	local delta = pb - pa
	return Vector3.new(delta.X, 0, delta.Z).Magnitude
end

-- Iterator over every kart Model across all match scenes. Snapshotted at start so mid-loop
-- spawns/despawns don't trip iteration.
function Karts.iterateAll(): () -> Model?
	local snapshot = MatchScene.eachKart()
	local i = 0
	return function(): Model?
		i += 1
		return snapshot[i]
	end
end

-- Driveable now: still parented in a scene's Karts folder with a Body in workspace. Refuses a
-- target that's mid-teleport / despawning.
function Karts.isAlive(kart: Model?): boolean
	if not kart then return false end
	local parent = kart.Parent
	if not (parent and parent.Name == "Karts") then return false end
	local body = Karts.getBody(kart)
	if not body then return false end
	return body:IsDescendantOf(workspace)
end

-- Walks up `descendant`'s Parent chain to the kart Model (numeric OwnerUserId),
-- stopping at workspace. For hit/collision code holding a BasePart.
function Karts.modelFromDescendant(descendant: Instance?): Model?
	local cur: Instance? = descendant
	while cur and cur ~= workspace do
		if cur:IsA("Model") and typeof(cur:GetAttribute("OwnerUserId")) == "number" then
			return cur :: Model
		end
		cur = cur.Parent
	end
	return nil
end

-- Cloaked (Invisibility) while Effect_Cloak_Until is in the future. Cloaked karts
-- are untargetable — opponents() and Targeting skip them. Synced server clock.
function Karts.isCloaked(kart: Model?): boolean
	if not kart then return false end
	local until_ = kart:GetAttribute("Effect_Cloak_Until")
	return typeof(until_) == "number" and workspace:GetServerTimeNow() <= until_
end

-- Immune (Shield's bubble, or a timed Effect_Immune_Until window). Immune karts are skipped by
-- every hostile targeting path the way cloaked ones are, so a shielded racer is not merely
-- unaffected — the cast never picks them up (no beam latch, no rocket lock, no trap trip).
-- Effects.isImmune delegates here; kept attribute-only so Karts stays free of an Effects cycle.
function Karts.isImmune(kart: Model?): boolean
	if not kart then return false end
	if kart:GetAttribute("ShieldActive") == true then return true end
	local until_ = kart:GetAttribute("Effect_Immune_Until")
	return typeof(until_) == "number" and workspace:GetServerTimeNow() <= until_
end

-- Match-layer scoping: abilities only ever target karts on the caster's EXACT layer. The lobby ("")
-- and training (MatchLayer.TRAINING) are each a layer of their own, so players reach each other
-- within one and can never reach into a live match. Mirrors client collision, not client visibility
-- -- a free-roam kart is VISIBLE to everyone, which is not the same as being hittable by them.
--
-- EXACT is why anything a training player must hit has to be SPAWNED on TRAINING, not on "": the
-- training dummies sat on "" and were quietly untargetable from the moment training got its own layer.
function Karts.layer(kart: Model?): string
	return if kart then MatchLayer.kartLayer(kart) else ""
end

function Karts.sameLayer(a: Model?, b: Model?): boolean
	return MatchLayer.collides(Karts.layer(a), Karts.layer(b))
end

-- Every kart whose OwnerUserId differs from excludeOwnerId, on the same match layer as the
-- excluder, and that HAS A POSITION. Cloaked karts are skipped unless includeCloaked = true, immune
-- (shielded) karts unless includeImmune = true — a support scan that legitimately reaches a
-- shielded ally passes it. Teammates are skipped as well — this is the broad phase every
-- offensive path runs through, so default-deny here is what keeps a missed call site ally-safe.
-- A support ability that deliberately reaches an ally (Magnetizer's draft) passes includeAllies.
function Karts.opponents(excludeOwnerId: number, includeCloaked: boolean?, includeAllies: boolean?, includeImmune: boolean?): { KartRef }
	local out: { KartRef } = {}
	local selfKart = Karts.findByOwner(excludeOwnerId)
	for _, m in MatchScene.eachKart() do
		local oid = m:GetAttribute("OwnerUserId")
		if typeof(oid) == "number" and oid ~= excludeOwnerId then
			-- POSITION IS THE TEST, not the part. Server-side a kart's truth is its sim state
			-- (KartRegistry, through the position provider) and the part is only an anchor -- a thin
			-- bot has no Body at all, and gating on one silently dropped every bot in the match from
			-- the broad phase that every offensive ability runs through.
			local pos = Karts.getPos(m)
			local body = Karts.getBody(m)
			if pos and body and (includeCloaked or not Karts.isCloaked(m)) and Karts.sameLayer(m, selfKart)
				and (includeImmune or not Karts.isImmune(m))
				and (includeAllies or not Karts.areAllies(selfKart, m))
			then
				table.insert(out, { kart = m, body = body, pos = pos, ownerId = oid :: number })
			end
		end
	end
	return out
end

-- Nearest opponent kart within maxRange of fromKart's Body, nil if none.
function Karts.findNearestOpponent(fromKart: Model, excludeOwnerId: number, maxRange: number): (KartRef?, number)
	local fromPos = Karts.getPos(fromKart)
	if not fromPos then return nil, math.huge end
	local best: KartRef? = nil
	local bestDist = math.huge
	for _, opp in Karts.opponents(excludeOwnerId) do
		local d = (opp.pos - fromPos).Magnitude
		if d <= maxRange and d < bestDist then
			best = opp
			bestDist = d
		end
	end
	return best, bestDist
end

-- Every opponent kart whose Body sits within `radius` studs of `origin`.
-- Cheap broad-phase for AoE abilities (Shockwave, BlackHole, Magnetizer).
function Karts.opponentsInRadius(origin: Vector3, excludeOwnerId: number, radius: number): { KartRef }
	local out: { KartRef } = {}
	for _, opp in Karts.opponents(excludeOwnerId) do
		if (opp.pos - origin).Magnitude <= radius then
			table.insert(out, opp)
		end
	end
	return out
end

export type ForceCtx = { forcedVictimId: number? }

-- Resolve the victim list for an OFFENSIVE cast — reconciles a normal cast with an
-- admin force-cast. Normal: owner's nearest opponent ("nearest") or everyone in
-- radius ("aoe"). Force-cast (ctx.forcedVictimId): the chosen kart is hit directly /
-- is the AoE epicentre, ignoring range, with the caster excluded. {} if nothing resolves.
function Karts.resolveOffensive(ownerId: number, ctx: ForceCtx?, mode: string, range: number): { KartRef }
	if ctx and ctx.forcedVictimId then
		local vkart = Karts.findByOwner(ctx.forcedVictimId)
		local vbody = Karts.getBody(vkart)
		local vpos = Karts.getPos(vkart)
		if not (vkart and vbody and vpos) then return {} end
		if mode == "aoe" then
			return Karts.opponentsInRadius(vpos, ownerId, range)
		end
		return { { kart = vkart :: Model, body = vbody :: BasePart, pos = vpos :: Vector3, ownerId = ctx.forcedVictimId } }
	end
	local kart = Karts.findByOwner(ownerId)
	local pos = Karts.getPos(kart)
	if not (kart and pos) then return {} end
	if mode == "aoe" then
		return Karts.opponentsInRadius(pos, ownerId, range)
	end
	local ref = Karts.findNearestOpponent(kart, ownerId, range)
	return if ref then { ref } else {}
end

-- AoE VFX epicentre: the forced victim's body on an admin cast, else the caster's.
-- Pairs with resolveOffensive so visual and gameplay agree. nil if that kart's absent.
function Karts.resolveOrigin(ownerId: number, ctx: ForceCtx?): Vector3?
	local who = if ctx and ctx.forcedVictimId then ctx.forcedVictimId else ownerId
	return Karts.getPos(Karts.findByOwner(who))
end

return Karts
