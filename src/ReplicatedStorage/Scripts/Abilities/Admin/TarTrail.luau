-- Client traps: onHit carries motion effects only; client-placed traps can't replicate a server status.
local Runtime = require(script.Parent.Parent.Util:WaitForChild("Runtime"))

local TAR = Color3.fromRGB(25, 25, 30)

return Runtime.compile({
	Id = "TarTrail",
	Name = "Tar Trail",
	Icon = "🛢️",
	Description = "Lay a trail of sticky tar behind you — karts that drive over it bog down and lose brakes.",
	Cooldown = 12.0,
	Shape = "trap",
	Steps = {
		{
			prim = "sequence",
			on = "client",
			repeatEvery = 0.8,
			count = 5,
			steps = {
				{
					prim = "trap",
					on = "client",
					ball = false,
					color = TAR,
					behindStuds = 6,
					radius = 6,
					lifetime = 18,
					onHit = {
						{ kind = "slow", factor = 0.35, duration = 2.2 },
						{ kind = "brakesCut", duration = 2.0 },
					},
				},
			},
		},
	},
})
