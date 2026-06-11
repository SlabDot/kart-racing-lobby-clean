--!strict
--@title: Abilities.TripMine
-- Drops a proximity mine behind the caster; first drive-through flings + stuns the
-- victim, then the mine is spent. One `trap` step. Live on spawn (no arm delay).

local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local CONFIG = {
	DropBehindStuds = 8,
	MineLifetimeSeconds = 20,
	FlingOutStudsSec = 55,
	FlingUpStudsSec = 60,
	StunSeconds = 0.6,
}
local LASER = Color3.fromRGB(255, 30, 30)

return Runtime.compile({
	Id = "TripMine",
	Disabled = true, -- parked: out of the active roster (see Abilities/init.luau)
	Name = "Trip Mine",
	Icon = "⚠️",
	Description = "Drop a proximity mine. Explodes when an opponent drives over it.",
	Cooldown = 6.0,
	Shape = "trap",

	Steps = {
		{ prim = "trap", on = "client",
			behindStuds = CONFIG.DropBehindStuds,
			-- Wide so a kart crossing the centre of the lane trips it.
			radius = 15,
			ball = false,
			size = Vector3.new(0.4, 0.4, 3),
			color = LASER,
			material = Enum.Material.Neon,
			destroyOnHit = true,
			lifetime = CONFIG.MineLifetimeSeconds,
			onHit = {
				{ kind = "fling", out = CONFIG.FlingOutStudsSec, up = CONFIG.FlingUpStudsSec, dirFrom = "caster" },
				{ kind = "stun", duration = CONFIG.StunSeconds },
			},
		},
	},
})
