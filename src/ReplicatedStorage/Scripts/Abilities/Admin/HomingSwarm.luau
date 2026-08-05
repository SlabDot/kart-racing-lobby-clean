-- Client projectile: onHit carries motion effects only; statuses must be server-stamped.
local Runtime = require(script.Parent.Parent.Util:WaitForChild("Runtime"))

local SWARM = Color3.fromRGB(255, 80, 200)

return Runtime.compile({
	Id = "HomingSwarm",
	Name = "Homing Swarm",
	Icon = "🛰️",
	Description = "A homing bolt that curves into the nearest kart and stuns it.",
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
			-- Must outrun a boosted kart (peak ~276 studs/s) or the bolt just trails its target until
			-- maxFlightSec expires; homing can steer, it can't close a speed deficit.
			speed = 320,
			turnRateDeg = 200,
			maxFlightSec = 2.5,
			hitRadius = 6,
			blastRadius = 12,
			onHit = {
				{ kind = "knockback", speed = 80, dirFrom = "caster" },
				{ kind = "stun", duration = 1.3 },
			},
		},
	},
})
