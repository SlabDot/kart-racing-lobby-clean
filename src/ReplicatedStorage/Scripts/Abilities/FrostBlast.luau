-- Frost status is inert until a follow-up reads it (Shatterwave shatters a frosted victim).
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local FROST = Color3.fromRGB(120, 220, 255)

return Runtime.compile({
	Id = "FrostBlast",
	Disabled = true, -- parked: not in active roster
	Name = "Frost Blast",
	Icon = "❄️",
	Description = "Freeze the nearest kart — it slows hard and is left frosted (set up a Shatter).",
	Cooldown = 8.0,
	Shape = "nearest",
	Range = 40,
	requireTarget = true,
	Steps = {
		{ prim = "effect", on = "server", kind = "slow", factor = 0.3, duration = 2.5 },
		{ prim = "status", on = "server", id = "Frost", duration = 5 },
		{ prim = "vfx", on = "client", kind = "beam", color = FROST, thickness = 1.2, time = 0.35 },
		{ prim = "vfx", on = "client", kind = "flash", at = "victim", color = FROST, time = 1.0 },
	},

	Preview = function(kart, kit, ctx)
		if not kit.vfx("Beam", "front") then
			kit.beam(FROST, { len = 30, thick = 1.2, dir = kit.camDir(), dur = 0.35 })
		end
		kit.flash(FROST, 1.0)
	end,
})
