--!strict
--@title: Abilities.Util.StatusTracker
--[[
	Buffs / debuffs as first-class, combo-queryable state — with ZERO new wire
	protocol. A status is just an `Effect_Status_<id>_Until` attribute stamped on
	the kart Model by the SERVER (synced GetServerTimeNow clock), exactly the
	convention Effects.* and Karts.getActiveEffects already use:
	  * server-set attributes replicate to every client AND are readable on the
	    server, so combos resolve identically on server + spectators;
	  * Karts.getActiveEffects already surfaces them (its ^Effect_(.+)_Until$
	    regex returns "Status_<id>"), so nothing else needs teaching.

	This is the substrate the v4 combo engine queries: "did the victim already
	have Frost when Shockwave hit?" → Status.active(victimKart, "Frost").

	Stamp on the SERVER only (client attribute writes don't replicate up).

	Optional metadata (Status.register) lets cleanse target a class of statuses
	("debuff") and lets a HUD show an icon — but a status works with no metadata.
]]

local Status = {}

export type StatusKind = "buff" | "debuff"
export type StatusMeta = { kind: StatusKind?, icon: string?, color: Color3?, tags: { string }? }

local META: { [string]: StatusMeta } = {}

local function now(): number
	return workspace:GetServerTimeNow()
end

local function attrName(id: string): string
	return "Effect_Status_" .. id .. "_Until"
end

-- Declare a status's display/cleanse metadata (optional; call once at load).
function Status.register(id: string, meta: StatusMeta)
	META[id] = meta
end

function Status.meta(id: string): StatusMeta?
	return META[id]
end

-- Stamp `id` on the kart for `durationSec`. SERVER ONLY (replicates down). A
-- re-grant extends via the later deadline (max-rule), never shortens.
function Status.grant(kart: Model, id: string, durationSec: number)
	local untilT = now() + durationSec
	local cur = kart:GetAttribute(attrName(id))
	if typeof(cur) == "number" and cur > untilT then
		return
	end
	kart:SetAttribute(attrName(id), untilT)
end

-- Clear a single status (e.g. a combo consuming Frost). SERVER ONLY.
function Status.clear(kart: Model, id: string)
	kart:SetAttribute(attrName(id), nil)
end

-- Is `id` currently active on the kart? (Synced clock — valid on server + every
-- client.)
function Status.active(kart: Model?, id: string): boolean
	if not kart then return false end
	local untilT = kart:GetAttribute(attrName(id))
	return typeof(untilT) == "number" and now() <= untilT
end

-- Set of active status ids on the kart, e.g. { Frost = true, Empower_Next = true }.
function Status.activeSet(kart: Model?): { [string]: boolean }
	local out: { [string]: boolean } = {}
	if not kart then return out end
	local t = now()
	for name, val in kart:GetAttributes() do
		if typeof(val) == "number" then
			local id = string.match(name, "^Effect_Status_(.+)_Until$")
			if id and t <= val then
				out[id] = true
			end
		end
	end
	return out
end

-- Remove every active status whose metadata kind matches `kindFilter`
-- ("buff" | "debuff" | "any"). The cleanse/dispel primitive. SERVER ONLY.
-- Statuses with no registered metadata are treated as "debuff" (the common case)
-- so a generic cleanse still strips them unless `kindFilter == "buff"`.
function Status.cleanse(kart: Model, kindFilter: string): number
	local removed = 0
	for name, val in kart:GetAttributes() do
		if typeof(val) == "number" then
			local id = string.match(name, "^Effect_Status_(.+)_Until$")
			if id then
				local meta = META[id]
				local kind = (meta and meta.kind) or "debuff"
				if kindFilter == "any" or kind == kindFilter then
					kart:SetAttribute(name, nil)
					removed += 1
				end
			end
		end
	end
	return removed
end

return Status
