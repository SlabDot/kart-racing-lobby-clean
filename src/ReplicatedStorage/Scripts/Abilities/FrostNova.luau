local Kit = require(script.Parent.Util:WaitForChild("Kit"))

local FROST = Color3.fromRGB(120, 220, 255)
local ICE = Color3.fromRGB(220, 245, 255)

return Kit.define({
	Id = "FrostNova",
	Disabled = true, -- parked: not in active roster
	Name = "Frost Nova",
	Icon = "❄️",
	Description = "Burst of frost — nearby karts skid, spin, and freeze for a beat.",
	Cooldown = 10.0,
	Target = { shape = "aoe", range = 24 },
	Effects = {
		{ kind = "slow", factor = 0.25, duration = 2.2 },
		{ kind = "brakesCut", duration = 1.6 },
		{ kind = "knockback", speed = 45 },
		{ kind = "tumble", radPerSec = math.rad(220), duration = 0.8 },
	},
	VFX = {
		{ kind = "ring", at = "origin", color = FROST, to = 24, time = 0.55 },
		{ kind = "burst", at = "origin", color = ICE, to = 12, time = 0.45 },
		{ kind = "flash", at = "victim", color = FROST, time = 1.0 },
		{ kind = "particles", at = "victim", color = FROST, count = 24 },
		{ kind = "sound", at = "origin", volume = 0.7 },
	},

	Preview = function(kart, kit, ctx)
		if not kit.authored("ground") then
			kit.ring(FROST, 0.5, 24, 0.55)
			kit.burst(ICE, 24, { size = 12, speedMin = 10, speedMax = 20 })
			kit.burst(FROST, 24, { speedMin = 4, speedMax = 10, lifeMax = 1.1 })
			kit.flash(FROST, 1.0)
		end
	end,
})
