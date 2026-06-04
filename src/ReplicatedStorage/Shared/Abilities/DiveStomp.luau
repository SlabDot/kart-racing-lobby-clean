-- DiveStomp: grounded = small AoE shove; airborne Variant = dive-bomb the caster
-- down (driver apply) then fling + stun the AoE on landing.
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local IMPACT = Color3.fromRGB(255, 170, 60)
local DUST = Color3.fromRGB(210, 180, 140)

return Runtime.compile({
	Id = "DiveStomp",
	Name = "Dive Stomp",
	Icon = "🦶",
	Description = "Ground shove — but cast mid-air to dive-bomb down and stomp everyone flat.",
	Cooldown = 8.0,
	Shape = "aoe",
	Range = 20,
	Steps = {
		{ prim = "effect", on = "server", kind = "knockback", speed = 55 },
		{ prim = "vfx", on = "client", kind = "ring", at = "origin", color = DUST, to = 20, time = 0.5 },
	},
	Variants = {
		{
			match = function(act)
				return act.airborne == true
			end,
			steps = {
				{
					prim = "apply",
					on = "driver",
					fn = function(state, _act)
						state.verticalVel = -160
						state.onGround = false
						state.justLeftGround = true
					end,
				},
				{ prim = "effect", on = "server", kind = "fling", up = 90, out = 40, dirFrom = "caster" },
				{ prim = "effect", on = "server", kind = "stun", duration = 1.2 },
				{ prim = "vfx", on = "client", kind = "burst", at = "origin", color = IMPACT, to = 16, time = 0.45 },
				{ prim = "vfx", on = "client", kind = "ring", at = "origin", color = IMPACT, to = 20, time = 0.55 },
			},
		},
	},
})
