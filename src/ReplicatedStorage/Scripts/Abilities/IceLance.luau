local Kit = require(script.Parent.Util:WaitForChild("Kit"))

local FROST = Color3.fromRGB(120, 220, 255)
local ICE = Color3.fromRGB(220, 245, 255)

return Kit.define({
	Id = "IceLance",
	Disabled = true, -- parked: not in active roster
	Name = "Ice Lance",
	Icon = "🧊",
	Description = "Fire an ice lance at the nearest kart — it slows hard and loses grip.",
	Cooldown = 8.0,
	Target = { shape = "nearest", range = 40, requireTarget = true },
	Effects = {
		{ kind = "slow", factor = 0.3, duration = 2.5 },
		{ kind = "brakesCut", duration = 1.8 },
	},
	VFX = {
		{ kind = "beam", color = FROST, thickness = 1.2, time = 0.35 },
		{ kind = "flash", at = "victim", color = FROST, time = 1.0 },
		{ kind = "burst", at = "victim", color = ICE, to = 8, time = 0.35 },
	},

	Preview = function(kart, kit, ctx)
		if not kit.vfx("Beam", "front") then
			kit.projectile(ICE, { size = Vector3.new(0.6, 0.6, 4), boom = 8, dist = 30, dur = 0.35 })
		end
		kit.flash(FROST, 1.0)
	end,
})
