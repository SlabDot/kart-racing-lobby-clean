--[[
	FrostNova — declarative AbilityKit example (AoE). Proves the kit: pure data,
	force-cast-aware for free (admins can apply it TO a chosen kart and it centres
	on them). A burst of frost: nearby karts skid, spin, and freeze for a beat.
]]
local Kit = require(script.Parent.Util:WaitForChild("Kit"))

local FROST = Color3.fromRGB(120, 220, 255)
local ICE = Color3.fromRGB(220, 245, 255)

return Kit.define({
	Id = "FrostNova",
	Name = "Frost Nova",
	Icon = "❄️",
	Description = "Burst of frost — nearby karts skid, spin, and freeze for a beat.",
	Cooldown = 9.0,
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
})
