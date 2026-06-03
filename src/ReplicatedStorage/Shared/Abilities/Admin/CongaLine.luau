--!strict
--[[
	CongaLine ("Choo Choo") — yank every nearby kart in and tether them BEHIND
	you, so the whole lobby gets dragged along in a chaotic conga line for a few
	seconds whether they like it or not. Reuses the Magnetizer pull channel
	(park-behind) on every opponent in range at once.
]]

local Karts = require(script.Parent.Parent.Util:WaitForChild("Karts"))
local VFX = require(script.Parent.Parent.Util:WaitForChild("VFX"))
local Effects = require(script.Parent.Parent.Util:WaitForChild("Effects"))

local CONFIG = {
	Radius = 42,
	Duration = 3.5,
	Color = Color3.fromRGB(120, 220, 255),
}

return {
	Id = "CongaLine",
	Name = "Choo Choo",
	Icon = "🚂",
	Description = "Drag every nearby kart into a conga line behind you. All aboard!",
	Cooldown = 12.0,
	Shape = "aoe",
	Config = CONFIG,

	CanActivate = function(ownerId: number): (boolean, string?)
		local body = Karts.getBody(Karts.findByOwner(ownerId))
		if not body then return false, "no-kart" end
		if #Karts.opponentsInRadius(body.Position, ownerId, CONFIG.Radius) == 0 then
			return false, "no-target"
		end
		return true
	end,

	-- Force-cast: the chosen victim becomes the engine — everyone near THEM is
	-- pulled into a line behind THEM (not behind the admin).
	OnServerActivated = function(ownerId: number, ctx: Karts.ForceCtx?)
		local engineId = if ctx and ctx.forcedVictimId then ctx.forcedVictimId else ownerId
		local body = Karts.getBody(Karts.findByOwner(engineId))
		if not body then return end
		for _, opp in Karts.opponentsInRadius(body.Position, engineId, CONFIG.Radius) do
			Effects.pull(opp.kart, engineId, "park-behind", CONFIG.Duration)
		end
	end,

	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?, ctx: Karts.ForceCtx?)
		local origin = Karts.resolveOrigin(ownerId, ctx)
		if not origin then return end
		VFX.burstRing(origin, CONFIG.Color, 1, CONFIG.Radius, 0.6)
		VFX.burstSphere(origin, CONFIG.Color, 2, 8, 0.4)
	end,
}
