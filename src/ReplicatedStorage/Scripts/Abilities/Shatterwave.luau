-- Combo fires against a Frost-marked victim and consumes the Frost so it can't re-trigger free.
local Runtime = require(script.Parent.Util:WaitForChild("Runtime"))

local SHOCK = Color3.fromRGB(180, 80, 255)
local FROST = Color3.fromRGB(120, 220, 255)
local ICE = Color3.fromRGB(220, 245, 255)

return Runtime.compile({
	Id = "Shatterwave",
	Disabled = true, -- parked: not in active roster
	Name = "Shatterwave",
	Icon = "🌀",
	Description = "Shockwave that knocks karts back — SHATTERS any frosted kart, flinging it skyward.",
	Cooldown = 10.0,
	Shape = "aoe",
	Range = 22,
	Steps = {
		{ prim = "effect", on = "server", kind = "knockback", speed = 60 },
		{ prim = "vfx", on = "client", kind = "ring", at = "origin", color = SHOCK, to = 22, time = 0.55 },
	},
	Combos = {
		{
			needs = { victimStatus = "Frost" },
			consume = true,
			steps = {
				{ prim = "effect", on = "server", kind = "fling", up = 120, out = 50, dirFrom = "caster" },
				{ prim = "effect", on = "server", kind = "tumble", radPerSec = math.rad(540), duration = 1.2 },
				{ prim = "vfx", on = "client", kind = "burst", at = "victim", color = ICE, to = 14, time = 0.45 },
				{ prim = "vfx", on = "client", kind = "flash", at = "victim", color = FROST, time = 0.9 },
			},
		},
	},

	Preview = function(kart, kit, ctx)
		if not kit.authored("ground") then
			kit.ring(SHOCK, 0.5, 22, 0.55)
			kit.burst(ICE, 30, { size = 14, speedMin = 14, speedMax = 26 })
			kit.debris(SHOCK, 14)
			kit.flash(FROST, 0.9)
		end
	end,
})
