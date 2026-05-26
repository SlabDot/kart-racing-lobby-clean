--!strict
local Types = require(script.Parent.Parent.Kart:WaitForChild("Types"))

local Karts = require(script.Parent.Util:WaitForChild("Karts"))
local VFX = require(script.Parent.Util:WaitForChild("VFX"))

local RADIUS = 22
local PUSH_OUT = 8
local PUSH_OUT_LOCAL = 11      -- slightly stronger kick when LocalPlayer is the victim
local PUSH_UP = 2
local PUSH_UP_LOCAL = 3
local RING_COLOR = Color3.fromRGB(180, 80, 255)

return {
	Id = "Shockwave",
	Name = "Shockwave",
	Icon = "🟣",
	Description = "Burst of purple energy that flings nearby karts off-course.",
	Cooldown = 8.0,
	OnActivated = function(ownerId: number, _abilityId: string, _kartModel: Model?)
		local activator = Karts.findByOwner(ownerId)
		local body = Karts.getBody(activator)
		if not body then return end

		local origin = body.Position
		-- Visual: flat ring + filled sphere expand outward from the kart.
		VFX.burstRing(origin, RING_COLOR, 0.5, RADIUS, 0.4)
		local sphere = VFX.burstSphere(origin, RING_COLOR, 1, RADIUS - 2, 0.4)
		sphere.Transparency = 0.5  -- start slightly translucent so the ring reads on top

		-- Knockback every opponent in range.
		for _, opp in Karts.opponentsInRadius(origin, ownerId, RADIUS) do
			local flat = opp.body.Position - origin
			flat = Vector3.new(flat.X, 0, flat.Z)
			local dir = if flat.Magnitude > 0.001 then flat.Unit else Vector3.new(1, 0, 0)
			local isLocal = Karts.isLocalActivator(opp.ownerId)
			local out = if isLocal then PUSH_OUT_LOCAL else PUSH_OUT
			local up = if isLocal then PUSH_UP_LOCAL else PUSH_UP
			VFX.knockbackTween(opp.body, dir, out, up, 0.25, 0.4)
		end
	end,
}
