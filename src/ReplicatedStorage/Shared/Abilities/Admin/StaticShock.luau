-- StaticShock (admin) — zap the nearest kart: a jolt that stuns and spins them out.
local Kit = require(script.Parent.Parent.Util:WaitForChild("Kit"))

local SPARK = Color3.fromRGB(255, 240, 90)

return Kit.define({
	Id = "StaticShock",
	Name = "Static Shock",
	Icon = "⚡",
	Description = "Zap the nearest kart — a jolt that stuns and spins them out.",
	Cooldown = 8.0,
	Target = { shape = "nearest", range = 40, requireTarget = true },
	Effects = {
		{ kind = "stun", duration = 1.0 },
		{ kind = "tumble", radPerSec = math.rad(420), duration = 1.0 },
	},
	VFX = {
		{ kind = "beam", color = SPARK, thickness = 0.8, time = 0.25 },
		{ kind = "flash", at = "victim", color = SPARK, time = 0.8 },
		{ kind = "particles", at = "victim", color = SPARK, count = 30 },
		{ kind = "sound", at = "victim", volume = 0.7 },
	},
})
