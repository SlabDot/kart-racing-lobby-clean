--!strict
--@title: Abilities.Util.StatusTracker  (STAGED — overwrites the live copy on integrate)
--[[
	Buffs / debuffs as combo-queryable state with ZERO new wire protocol: a status
	is an `Effect_Status_<id>_Until` attribute stamped by the SERVER (synced
	GetServerTimeNow clock), the same convention Effects.* and Karts.getActiveEffects
	use (its ^Effect_(.+)_Until$ regex surfaces it as "Status_<id>"). Server-set
	attributes replicate to clients AND are readable on the server, so combos
	resolve identically on server + spectators.

	REVIEW FIX: grant/clear/cleanse now hard-require the server (client SetAttribute
	doesn't replicate up, so a client-side status would be invisible to the combo
	engine and spectators — fail loud instead of silently).
]]

local RunService = game:GetService("RunService")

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

-- Statuses must be stamped server-side. Warn-once-and-no-op on a client caller.
local warnedClient = false
local function assertServer(fnName: string): boolean
	if RunService:IsServer() then return true end
	if not warnedClient then
		warnedClient = true
		warn(string.format("[StatusTracker] %s called on the client — ignored (statuses must be server-stamped to replicate)", fnName))
	end
	return false
end

function Status.register(id: string, meta: StatusMeta)
	META[id] = meta
end
function Status.meta(id: string): StatusMeta?
	return META[id]
end

function Status.grant(kart: Model, id: string, durationSec: number)
	if not assertServer("grant") then return end
	local untilT = now() + durationSec
	local cur = kart:GetAttribute(attrName(id))
	if typeof(cur) == "number" and cur > untilT then return end
	kart:SetAttribute(attrName(id), untilT)
end

function Status.clear(kart: Model, id: string)
	if not assertServer("clear") then return end
	kart:SetAttribute(attrName(id), nil)
end

-- Read-only: valid on server AND every client (synced clock).
function Status.active(kart: Model?, id: string): boolean
	if not kart then return false end
	local untilT = kart:GetAttribute(attrName(id))
	return typeof(untilT) == "number" and now() <= untilT
end

function Status.activeSet(kart: Model?): { [string]: boolean }
	local out: { [string]: boolean } = {}
	if not kart then return out end
	local t = now()
	for name, val in kart:GetAttributes() do
		if typeof(val) == "number" then
			local id = string.match(name, "^Effect_Status_(.+)_Until$")
			if id and t <= val then out[id] = true end
		end
	end
	return out
end

function Status.cleanse(kart: Model, kindFilter: string): number
	if not assertServer("cleanse") then return 0 end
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
