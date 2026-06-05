--!strict
--@title: Abilities.Util.Karts
--[[
	Shared kart lookups for ability modules. Every ability used to roll
	its own `findKartByOwner` / iterate-workspace-Karts helper; this
	collects the common ones in one place.

	Conventions:
	  * Karts live under workspace.Karts as Model instances with an
	    OwnerUserId number attribute and a child BasePart named "Body".
	  * "Opponent" = any kart whose OwnerUserId differs from the
	    excludeOwnerId argument (callers usually pass the activator's id).
	  * Returns nil / empty arrays when prerequisites are missing — never
	    asserts. Abilities fire on every client and many edges (mid-
	    respawn, network race) leave the folder briefly empty.
]]

local Players = game:GetService("Players")

local Karts = {}

export type KartRef = {
	kart: Model,
	body: BasePart,
	ownerId: number,
}

local function getFolder(): Folder?
	local f = workspace:FindFirstChild("Karts")
	return if f and f:IsA("Folder") then f :: Folder else nil
end

function Karts.findByOwner(ownerId: number): Model?
	local folder = getFolder()
	if not folder then return nil end
	for _, m in folder:GetChildren() do
		if m:IsA("Model") and m:GetAttribute("OwnerUserId") == ownerId then
			return m
		end
	end
	return nil
end

function Karts.getBody(kartModel: Model?): BasePart?
	if not kartModel then return nil end
	local body = kartModel:FindFirstChild("Body")
	return if body and body:IsA("BasePart") then body :: BasePart else nil
end

-- OnActivated convenience: resolve (kart, body) for the standard per-client
-- effect entrypoint. kartModel is the dispatcher-supplied model (preferred);
-- falls back to an owner lookup. Returns (nil, nil) if either is missing so
-- callers early-out uniformly with `if not kart or not body then return end`
-- (that form narrows both to non-nil for strict typing).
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

-- Reads the equipped skin id for a given ability off the kart Model.
-- The Spawn lifecycle stamps `Skin_<abilityId>` attributes when the
-- kart spawns based on the player's profile, and re-stamps them on
-- equip changes. Returns nil = use default look.
function Karts.getSkin(kart: Model?, abilityId: string): string?
	if not kart then return nil end
	local v = kart:GetAttribute("Skin_" .. abilityId)
	return if typeof(v) == "string" and #v > 0 then v else nil
end

-- Per-kart mount point convention. Each kart Model's Body may carry
-- named Attachments that define WHERE abilities should weld props
-- onto that specific kart, so we don't have to guess offsets that
-- only work for one body size.
--
-- Lookup order (first found wins):
--   1. `AbilityMount_<id>`            — per-ability mount, direction-agnostic
--   2. `<id>Mount`                    — alt naming for the per-ability mount
--   3. `<FrontMount|BackMount>`       — generic mount for the requested direction
--
-- `direction` is "front" (default) or "back". The directional generic
-- fallback lets multiple "spawn-behind" abilities share a single
-- `BackMount` attachment without each authoring its own.
--
-- The attachment's WorldCFrame is the spawn pose for the prop, so
-- artists can rotate the attachment in Studio to set the prop's facing
-- without code changes.
export type MountDirection = "front" | "back"

function Karts.getMount(kart: Model?, abilityId: string, direction: MountDirection?): Attachment?
	if not kart then return nil end
	local genericMount = if direction == "back" then "BackMount" else "FrontMount"
	-- Names to try in order. The recursive search walks the WHOLE kart
	-- Model, so the artist can place the Attachment under Body or any
	-- nested cosmetic part — wherever feels natural in Studio.
	local names = {
		"AbilityMount_" .. abilityId,
		abilityId .. "Mount",
		genericMount,
		-- Common artist mistakes — accept these too so a misnamed
		-- attachment still works instead of silently falling back.
		(if direction == "back" then "Back" else "Front"),
		(if direction == "back" then "BackAttachment" else "FrontAttachment"),
	}
	for _, n in names do
		local found = kart:FindFirstChild(n, true)
		if found and found:IsA("Attachment") then return found end
	end
	-- One-shot warn per kart so the user sees in Output why the mount
	-- isn't being picked up. Stamped as an attribute so we don't spam
	-- on every re-activation.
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

-- Team membership convention. Server stamps `TeamId` (a string) onto
-- the kart Model at spawn from the player's matchmaking assignment.
-- "FFA" or missing = no team (free-for-all). Two karts on the SAME
-- non-FFA TeamId are allies.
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

-- Team color for nameplates / outlines / HUD. Stays out of the data
-- layer so we can re-skin without touching profiles. "FFA" and unknown
-- teams use a neutral gray.
local TEAM_COLORS: { [string]: Color3 } = {
	Red = Color3.fromRGB(235, 70, 70),
	Blue = Color3.fromRGB(80, 150, 240),
}
function Karts.teamColor(teamId: string?): Color3
	if not teamId then return Color3.fromRGB(180, 180, 180) end
	return TEAM_COLORS[teamId] or Color3.fromRGB(180, 180, 180)
end

-- Convenience: returns the world CFrame at which an ability should
-- spawn its prop. Uses the mount Attachment if the kart has one,
-- otherwise applies a body-local fallback CFrame (for legacy karts
-- without mounts). `direction` picks which generic mount to fall back
-- to ("front" vs "back").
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

-- Returns the Player whose UserId matches the kart's OwnerUserId
-- attribute. Nil if the player has left, the kart is nil, or the
-- attribute is missing/not a number.
function Karts.getOwnerPlayer(kart: Model?): Player?
	if not kart then return nil end
	local oid = kart:GetAttribute("OwnerUserId")
	if typeof(oid) ~= "number" then return nil end
	return Players:GetPlayerByUserId(oid :: number)
end

-- Active effect kinds applied to a kart. Effects are stamped as
-- `Effect_<Kind>_Until` number attributes (workspace:GetServerTimeNow()
-- deadline) by whichever ability owns the effect. Returns the kinds whose
-- deadline is still in the future, sorted alphabetically for determinism.
export type EffectName = string

function Karts.getActiveEffects(kart: Model?): { EffectName }
	local out: { EffectName } = {}
	if not kart then return out end
	-- Synced server clock to match the stamps (see Effects.luau `now`); the
	-- stamper and this reader are usually on different machines.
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

-- Flat (XZ) distance between two karts' Body parts. Returns math.huge
-- if either kart or Body is missing — callers comparing against a
-- finite range will correctly reject.
function Karts.distance(a: Model?, b: Model?): number
	local ba, bb = Karts.getBody(a), Karts.getBody(b)
	if not ba or not bb then return math.huge end
	local delta = bb.Position - ba.Position
	return Vector3.new(delta.X, 0, delta.Z).Magnitude
end

-- Iterator over every Model child of workspace.Karts. The child list
-- is snapshotted once at iteration start so mid-loop spawns/despawns
-- don't trip the iteration. Use as:
--   for kart in Karts.iterateAll() do ... end
function Karts.iterateAll(): () -> Model?
	local folder = getFolder()
	local snapshot: { Instance } = if folder then folder:GetChildren() else {}
	local i = 0
	return function(): Model?
		while i < #snapshot do
			i += 1
			local child = snapshot[i]
			if child:IsA("Model") then
				return child :: Model
			end
		end
		return nil
	end
end

-- Heuristic "is this kart driveable right now": exists, is parented
-- to workspace.Karts, and has a Body part still inside workspace.
-- Abilities use this to refuse activation against a target that's
-- mid-teleport / despawning.
function Karts.isAlive(kart: Model?): boolean
	if not kart then return false end
	local folder = getFolder()
	if not folder or kart.Parent ~= folder then return false end
	local body = Karts.getBody(kart)
	if not body then return false end
	return body:IsDescendantOf(workspace)
end

-- Walks up `descendant`'s Parent chain looking for the kart Model
-- (identified by a numeric OwnerUserId attribute). Used by hit /
-- collision code that gets a BasePart and needs to know which kart
-- it belongs to. Stops at workspace.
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

-- A kart is "cloaked" (Invisibility) while its Effect_Cloak_Until deadline is
-- in the future. Cloaked karts are untargetable: opponents() and the Targeting
-- helpers skip them, so no opponent ability can select one. Synced server clock
-- to match the stamp (see Effects.luau `now`).
function Karts.isCloaked(kart: Model?): boolean
	if not kart then return false end
	local until_ = kart:GetAttribute("Effect_Cloak_Until")
	return typeof(until_) == "number" and workspace:GetServerTimeNow() <= until_
end

-- Every kart in workspace.Karts whose OwnerUserId differs from
-- excludeOwnerId AND that has a Body part. Cloaked karts are skipped (so
-- targeted abilities can't pick an invisible kart); pass includeCloaked = true
-- to override. Order is not guaranteed.
function Karts.opponents(excludeOwnerId: number, includeCloaked: boolean?): { KartRef }
	local out: { KartRef } = {}
	local folder = getFolder()
	if not folder then return out end
	for _, m in folder:GetChildren() do
		if m:IsA("Model") then
			local oid = m:GetAttribute("OwnerUserId")
			if typeof(oid) == "number" and oid ~= excludeOwnerId then
				local body = Karts.getBody(m)
				if body and (includeCloaked or not Karts.isCloaked(m)) then
					table.insert(out, { kart = m, body = body, ownerId = oid :: number })
				end
			end
		end
	end
	return out
end

-- Nearest opponent kart within maxRange of fromKart's Body. Returns nil
-- if no kart matches. Useful for targeted abilities (Slime, BEWARE,
-- FreakyFriday, CutTheBrakes).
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

-- Resolve the victim list for an OFFENSIVE ability cast — the single place that
-- reconciles a normal cast with an admin force-cast.
--   * Normal cast (ctx nil / no forcedVictimId): the owner's nearest opponent
--     ("nearest") or everyone in radius around the owner ("aoe").
--   * Force-cast (ctx.forcedVictimId set, owner = the admin caster): the CHOSEN
--     kart is hit directly ("nearest") or is the AoE epicentre ("aoe") — so an
--     admin "apply ability to player X" reliably lands ON X, never on X's
--     neighbour, and never depends on range/cooldown. The caster (owner) is
--     excluded from the AoE so the admin isn't caught in their own cast.
-- Returns {} when nothing resolves (no kart / out of range).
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

-- The epicentre an AoE ability should draw its VFX at: the forced victim's body
-- on an admin cast, else the caster's own body. Pairs with resolveOffensive so
-- the visual and the gameplay agree on where the blast is centred. nil if the
-- relevant kart isn't present.
function Karts.resolveOrigin(ownerId: number, ctx: ForceCtx?): Vector3?
	local who = if ctx and ctx.forcedVictimId then ctx.forcedVictimId else ownerId
	local body = Karts.getBody(Karts.findByOwner(who))
	return if body then body.Position else nil
end

return Karts
