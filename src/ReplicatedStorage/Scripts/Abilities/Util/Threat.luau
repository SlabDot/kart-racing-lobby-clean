--!strict
--@title: Abilities.Util.Threat
--[[@description:
	"There is a hostile thing at this position, and it belongs to them." One tag + one attribute,
	stamped where abilities put hazards into the world, so a HUD can ask what is coming without
	knowing a single ability by name (the rear markers in OtherPlayersController are the first reader).

	CLIENT-ONLY, deliberately. Every hazard here is already simulated client-locally on each machine,
	and a tag written on the server would replicate — which for a rocket would tell every player about
	a missile that is only ever aimed at one of them. Marking locally keeps a threat a fact about THIS
	screen, the same way RocketLauncher's "!!" billboard already is.

	Marked at the four choke points rather than per ability: Traps.watchLocal (every trap, and it has
	already decided the thing can hit you), Runtime's `projectile` primitive (every thrown ability),
	RocketLauncher (its own integrator), plus the two bespoke zones — BlackHole and DiscoFever.
	Nothing needs unmarking: the tag dies with the instance.
]]

local CollectionService = game:GetService("CollectionService")
local RunService = game:GetService("RunService")

local Threat = {}

Threat.TAG = "AbilityThreat"
Threat.OWNER_ATTR = "ThreatOwnerId"

local IS_SERVER = RunService:IsServer()

-- `ownerUserId` is the CASTER, not the victim: whose hazard this is is what a reader needs to decide
-- ally-or-enemy, and every hostile path has already filtered friendly fire before it gets here.
function Threat.mark(inst: Instance?, ownerUserId: number?)
	if not inst or IS_SERVER or typeof(ownerUserId) ~= "number" then
		return
	end
	inst:SetAttribute(Threat.OWNER_ATTR, ownerUserId)
	CollectionService:AddTag(inst, Threat.TAG)
end

function Threat.ownerOf(inst: Instance): number?
	local id = inst:GetAttribute(Threat.OWNER_ATTR)
	return if typeof(id) == "number" then id else nil
end

-- Hazards are a mix of Models (a trap container, the BlackHole holder) and bare Parts (a projectile),
-- so the reader gets one call rather than a type test at every site.
function Threat.positionOf(inst: Instance): Vector3?
	if inst:IsA("BasePart") then
		return (inst :: BasePart).Position
	elseif inst:IsA("Model") then
		local ok, pivot = pcall(function()
			return (inst :: Model):GetPivot()
		end)
		return if ok then pivot.Position else nil
	end
	return nil
end

function Threat.each(): { Instance }
	return CollectionService:GetTagged(Threat.TAG)
end

return Threat
