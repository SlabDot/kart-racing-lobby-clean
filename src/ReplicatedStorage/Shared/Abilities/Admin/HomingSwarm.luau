-- HomingSwarm (admin) — launches a homing bolt at the nearest opponent that knocks back + stuns on contact.
-- Client-surface, victim-authoritative projectile. onHit carries only motion/control effects, never a status: statuses must be SERVER-stamped and a client projectile can't replicate one up.
local Runtime = require(script.Parent.Parent.Util:WaitForChild("Runtime"))

local SWARM = Color3.fromRGB(255, 80, 200)

return Runtime.compile({
	Id = "HomingSwarm",
	Name = "Homing Swarm",
	Icon = "🛰️",
	Description = "Launch a homing bolt at the nearest kart — it curves in, knocks back and stuns.",
	Cooldown = 10.0,
	Shape = "nearest",
	Range = 120,
	requireTarget = true,
	Steps = {
		{
			prim = "projectile",
			on = "client",
			homing = true,
			ball = true,
			color = SWARM,
			speed = 110,
			turnRateDeg = 200,
			maxFlightSec = 5,
			hitRadius = 6,
			blastRadius = 12,
			onHit = {
				{ kind = "knockback", speed = 80, dirFrom = "caster" },
				{ kind = "stun", duration = 1.3 },
			},
		},
	},
})
