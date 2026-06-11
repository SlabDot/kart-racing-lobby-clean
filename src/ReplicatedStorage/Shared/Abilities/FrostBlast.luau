-- FrostBlast: slow the nearest kart and stamp it with the `Frost` status. Frost is
-- inert until a follow-up reads it (cast Shatterwave on a frosted victim to shatter).
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local FROST = Color3.fromRGB(120, 220, 255)

return Runtime.compile({
	Id = "FrostBlast",
	Disabled = true, -- parked: out of the active roster (see Abilities/init.luau)
	Name = "Frost Blast",
	Icon = "❄️",
	Description = "Freeze the nearest kart — it slows hard and is left frosted (set up a Shatter).",
	Cooldown = 7.0,
	Shape = "nearest",
	Range = 40,
	requireTarget = true,
	Steps = {
		{ prim = "effect", on = "server", kind = "slow", factor = 0.3, duration = 2.5 },
		{ prim = "status", on = "server", id = "Frost", duration = 5 },
		{ prim = "vfx", on = "client", kind = "beam", color = FROST, thickness = 1.2, time = 0.35 },
		{ prim = "vfx", on = "client", kind = "flash", at = "victim", color = FROST, time = 1.0 },
	},
})
