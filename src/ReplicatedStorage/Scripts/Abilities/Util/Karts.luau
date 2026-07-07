--!strict
--@title: Abilities.Util.Karts
-- Shared kart lookups. Karts are Models (OwnerUserId attribute + child BasePart "Body") living in
-- their match's scene (MatchScene: workspace.Matches.<id>.Karts). Always go through MatchScene, never
-- a hardcoded folder. Returns nil/empty rather than asserting — scenes are briefly empty mid-respawn.

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MatchLayer = require(ReplicatedStorage.Scripts.MatchLayer)
local MatchScene = require(ReplicatedStorage.Scripts.MatchScene)

local Karts = {}

export type KartRef = {
	kart: Model,
	body: BasePart,
	ownerId: number,
}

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
	-- One-shot warn per kart (flag stamped as an attribute) so it doesn't spam.
	local warnFlag = "MountWarned_" .. abilityId .. "_" .. (direction or "front")
	if not kart:GetAttribute(warnFlag) then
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

-- "FFA" and unknown teams use gray.
local TEAM_COLORS: { [string]: Color3 } = {
	Red = Color3.fromRGB(235, 70, 70),
	Blue = Color3.fromRGB(80, 150, 240),
}
function Karts.teamColor(teamId: string?): Color3
	if not teamId then return Color3.fromRGB(180, 180, 180) end
	return TEAM_COLORS[teamId] or Color3.fromRGB(180, 180, 180)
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
	local body = Karts.getBody(kart)
	if not body then return nil end
	local default = if direction == "back"
		then CFrame.new(0, 0.5, 4)
		else CFrame.new(0, 1.5, -4)
	return body.CFrame * (fallbackLocal or default)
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
	local ba, bb = Karts.getBody(a), Karts.getBody(b)
	if not ba or not bb then return math.huge end
	local delta = bb.Position - ba.Position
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

-- Match-layer scoping: abilities only ever target karts on the caster's layer. A free-roam
-- kart (empty "MatchId") shares with everyone, so lobby/training casting is unaffected; karts
-- in a different match are invisible to targeting. Mirrors client visibility/collision.
function Karts.layer(kart: Model?): string
	return if kart then MatchLayer.kartLayer(kart) else ""
end

function Karts.sameLayer(a: Model?, b: Model?): boolean
	return MatchLayer.shares(Karts.layer(a), Karts.layer(b))
end

-- Every kart whose OwnerUserId differs from excludeOwnerId, on the same match layer as the
-- excluder, and that has a Body. Cloaked karts are skipped unless includeCloaked = true.
function Karts.opponents(excludeOwnerId: number, includeCloaked: boolean?): { KartRef }
	local out: { KartRef } = {}
	local selfKart = Karts.findByOwner(excludeOwnerId)
	for _, m in MatchScene.eachKart() do
		local oid = m:GetAttribute("OwnerUserId")
		if typeof(oid) == "number" and oid ~= excludeOwnerId then
			local body = Karts.getBody(m)
			if body and (includeCloaked or not Karts.isCloaked(m)) and Karts.sameLayer(m, selfKart) then
				table.insert(out, { kart = m, body = body, ownerId = oid :: number })
			end
		end
	end
	return out
end

-- Nearest opponent kart within maxRange of fromKart's Body, nil if none.
function Karts.findNearestOpponent(fromKart: Model, excludeOwnerId: number, maxRange: number): (KartRef?, number)
	local fromBody = Karts.getBody(fromKart)
	if not fromBody then return nil, math.huge end
	local best: KartRef? = nil
	local bestDist = math.huge
	for _, opp in Karts.opponents(excludeOwnerId) do
		local d = (opp.body.Position - fromBody.Position).Magnitude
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
		if (opp.body.Position - origin).Magnitude <= radius then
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
		if not (vkart and vbody) then return {} end
		if mode == "aoe" then
			return Karts.opponentsInRadius(vbody.Position, ownerId, range)
		end
		return { { kart = vkart :: Model, body = vbody :: BasePart, ownerId = ctx.forcedVictimId } }
	end
	local kart = Karts.findByOwner(ownerId)
	local body = Karts.getBody(kart)
	if not (kart and body) then return {} end
	if mode == "aoe" then
		return Karts.opponentsInRadius(body.Position, ownerId, range)
	end
	local ref = Karts.findNearestOpponent(kart, ownerId, range)
	return if ref then { ref } else {}
end

-- AoE VFX epicentre: the forced victim's body on an admin cast, else the caster's.
-- Pairs with resolveOffensive so visual and gameplay agree. nil if that kart's absent.
function Karts.resolveOrigin(ownerId: number, ctx: ForceCtx?): Vector3?
	local who = if ctx and ctx.forcedVictimId then ctx.forcedVictimId else ownerId
	local body = Karts.getBody(Karts.findByOwner(who))
	return if body then body.Position else nil
end

return Karts
