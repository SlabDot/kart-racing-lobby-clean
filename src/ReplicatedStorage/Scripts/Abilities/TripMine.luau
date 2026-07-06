--!strict
--@title: Abilities.TripMine
-- First drive-through flings + stuns, then the mine is spent. Live on spawn (no arm delay).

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
	Disabled = true, -- parked: not in active roster
	Name = "Trip Mine",
	Icon = "⚠️",
	Image = "rbxassetid://70797645203269",
	Description = "Drop a proximity mine. Explodes when an opponent drives over it.",
	Cooldown = 6.0,
	Shape = "trap",

	Preview = function(kart, kit, ctx)
		kit.prop({ size = Vector3.new(0.4, 0.4, 3), color = LASER, material = Enum.Material.Neon, back = CONFIG.DropBehindStuds, life = 2.2 })
		kit.authored("behind")
		local at = kit.anchor("behind").Position
		kit.burst(LASER, 10, { size = 1.2, speedMin = 1, speedMax = 4, light = 1, lifeMax = 0.6, at = at })
	end,

	Steps = {
		{ prim = "trap", on = "client",
			behindStuds = CONFIG.DropBehindStuds,
			-- wide so a kart crossing the lane centre trips it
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
